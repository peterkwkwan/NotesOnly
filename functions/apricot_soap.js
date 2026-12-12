'use strict';

// Publish-only SOAP sync for pelvirun@gmail.com. The note document is replaced
// by the app, so the Apricot note id and CN code live on
// orgs/{orgId}/notes/{noteId}/apricot/link. Sequence is the booking lookup,
// then the note GET, then savePack. Diagnosis answer text stays empty.

const {
  PRACTITIONER_ID,
  CLINIC_ID,
  ORIGIN,
  apricotContext,
  call,
  publicMessage,
  targetUidFor,
  matches,
  isApricotSyncEnabled,
  SyncStop,
} = require('./apricot_sync');

const PUBLISHED = 1;
const CLAIM_MS = 120000;
const TEMPLATE_ID = '6b06519084696f0009264f7a';
const SECTION_ID = '6b06519084696f0009264f75';
const QUESTION_IDS = [
  '6b06565884696f00092658dc',
  '6b06565884696f00092658dd',
  '6b06565884696f00092658de',
  '6b06565884696f00092658df',
  '6b06565884696f00092658e0',
];
const LOOKUP_MISS = 'Sync job for SOAP note failed - booking lookup returned no note';
const LOOKUP_MANY = 'Sync job for SOAP note failed - booking lookup returned more than one note';

function noteLinkRef(db, orgId, noteId) {
  return db.collection('orgs').doc(orgId).collection('notes').doc(noteId).collection('apricot').doc('link');
}

function appointmentLinkRef(db, orgId, appointmentId) {
  return db
    .collection('orgs')
    .doc(orgId)
    .collection('appointments')
    .doc(appointmentId)
    .collection('apricot')
    .doc('link');
}

function text(value) {
  return value == null ? '' : String(value);
}

function soapTexts(note) {
  return [
    text(note && note.subjective),
    text(note && note.objective),
    text(note && note.assessment),
    text(note && note.plan),
    '',
  ];
}

function questions(texts) {
  return QUESTION_IDS.map((id, index) => ({
    id,
    answer: { text: texts[index] },
  }));
}

function template(texts) {
  return {
    id: TEMPLATE_ID,
    code: 'CNT00014',
    name: 'Mandy SOAP',
    sections: [{ id: SECTION_ID, questions: questions(texts) }],
  };
}

function flag(value, fallback) {
  return typeof value === 'boolean' ? value : fallback;
}

function version(value) {
  const number = Number(value);
  return Number.isFinite(number) ? number : 0;
}

function idOnly(id) {
  return { id: text(id) };
}

function answerTexts(templateBody) {
  const found = [];
  function walk(node) {
    if (!node || typeof node !== 'object') return;
    if (node.answer && node.id && Object.prototype.hasOwnProperty.call(node.answer, 'text')) {
      found.push({ id: String(node.id), text: text(node.answer.text) });
    }
    for (const value of Object.values(node)) {
      if (Array.isArray(value)) value.forEach(walk);
      else if (value && typeof value === 'object') walk(value);
    }
  }
  walk(templateBody);
  return QUESTION_IDS.map((id) => {
    const hit = found.find((row) => row.id === id);
    return hit ? hit.text : null;
  });
}

function sameSent(link, note) {
  if (!link || !link.noteId || link.error || link.hasNote !== true) return false;
  const sent = soapTexts(note);
  return (
    text(link.sentSubjective) === sent[0] &&
    text(link.sentObjective) === sent[1] &&
    text(link.sentAssessment) === sent[2] &&
    text(link.sentPlan) === sent[3]
  );
}

async function readLink(ref) {
  const snap = await ref.get();
  return snap.exists ? snap.data() : null;
}

async function claim(ctx) {
  const now = ctx.now();
  return ctx.db.runTransaction(async (tx) => {
    const snap = await tx.get(ctx.linkRef);
    const data = snap.exists ? snap.data() : null;
    const claimedAt = data && data.creatingAt ? Date.parse(data.creatingAt) : NaN;
    if (data && data.creating && Number.isFinite(claimedAt) && now - claimedAt < CLAIM_MS) {
      return { ok: false };
    }
    tx.set(
      ctx.linkRef,
      { creating: true, creatingAt: new Date(now).toISOString(), practitionerUid: ctx.practitionerUid },
      { merge: true },
    );
    return { ok: true };
  });
}

async function writeError(ctx, message) {
  await ctx.linkRef.set(
    {
      error: message,
      creating: false,
      hasNote: false,
      practitionerUid: ctx.practitionerUid,
      updatedAt: new Date(ctx.now()).toISOString(),
    },
    { merge: true },
  );
}

async function writeSuccess(ctx, lookup, note) {
  const sent = soapTexts(note);
  await ctx.linkRef.set({
    noteId: lookup.id,
    noteCode: lookup.code || '',
    error: null,
    hasNote: true,
    creating: false,
    practitionerUid: ctx.practitionerUid,
    sentSubjective: sent[0],
    sentObjective: sent[1],
    sentAssessment: sent[2],
    sentPlan: sent[3],
    updatedAt: new Date(ctx.now()).toISOString(),
  });
}

function saveBody(lookup, opened, link) {
  const texts = soapTexts(opened.noteForText);
  const stored = template(texts);
  stored.sectionIndex = 0;
  return {
    consultationNote: {
      id: lookup.id,
      code: lookup.code || '',
      bookingId: link.bookingId,
      conTime: opened.conTime,
      noteVer: version(opened.noteVer),
      rxVer: version(opened.rxVer),
      isDraft: flag(opened.isDraft, true),
      isNoteDraft: flag(opened.isNoteDraft, true),
      isRxDraft: flag(opened.isRxDraft, true),
      hasNote: flag(opened.hasNote, false),
      clinicPatient: idOnly(link.patientId),
      practitioner: idOnly(link.practitionerId),
      clinic: idOnly(opened.clinicId),
      bookingDetail: idOnly(link.bookingId),
      complaints: '',
      findings: '',
      diagnosis: '',
      actions: '',
      latestTemplate: template(['', '', '', '', '']),
      storedTemplate: stored,
    },
    isUpdateNote: true,
  };
}

function echoed(response, texts) {
  const note = response && response.consultationNote;
  if (!note || note.hasNote !== true) return false;
  const got = answerTexts(note.storedTemplate);
  return texts.every((value, index) => got[index] === value);
}

function lookupNotes(json) {
  if (!Array.isArray(json)) {
    throw new SyncStop('Apricot booking lookup did not return a list');
  }
  return json;
}

async function syncNoteWrite(args) {
  if (!(await isApricotSyncEnabled(args.db, args.orgId))) {
    return { action: 'skip' };
  }
  const uid = await targetUidFor(args.auth, args.targetUid);
  const after = args.after;
  if (!matches(after, uid)) return { action: 'skip' };
  if (!after || after.deletedAt || Number(after.status) !== PUBLISHED) return { action: 'skip' };
  const appointmentId = text(after.appointmentId).trim();
  if (!appointmentId) return { action: 'skip' };

  const username = args.username != null ? args.username : process.env.APRICOT_USERNAME || '';
  const password = args.password != null ? args.password : process.env.APRICOT_PASSWORD || '';
  const ctx = apricotContext({ ...args, username, password });
  ctx.orgId = args.orgId;
  ctx.noteId = args.noteId;
  ctx.practitionerUid = text(after.practitionerUid);
  ctx.linkRef = noteLinkRef(args.db, args.orgId, args.noteId);

  try {
    const booking = await readLink(appointmentLinkRef(args.db, args.orgId, appointmentId));
    const practitionerId =
      booking && booking.booking && booking.booking.practitioner && booking.booking.practitioner.id
        ? booking.booking.practitioner.id
        : PRACTITIONER_ID;
    if (!booking || !booking.bookingId || !booking.patientId || booking.removed === true) {
      return { action: 'skip' };
    }
    const existing = await readLink(ctx.linkRef);
    if (sameSent(existing, after)) return { action: 'unchanged' };

    const claimed = await claim(ctx);
    if (!claimed.ok) return { action: 'busy' };

    const link = {
      bookingId: booking.bookingId,
      patientId: booking.patientId,
      practitionerId,
    };
    const lookupUrl =
      `${ORIGIN}/services/aepsmsope/api/consultation-notes/booking/` +
      `${encodeURIComponent(link.bookingId)}?target=note`;
    const lookupRes = await call(ctx, lookupUrl);
    if (lookupRes.status !== 200) {
      throw new SyncStop(`Apricot booking lookup returned HTTP ${lookupRes.status}`);
    }
    const rows = lookupNotes(lookupRes.json);
    if (rows.length !== 1) {
      const message = rows.length === 0 ? LOOKUP_MISS : LOOKUP_MANY;
      await writeError(ctx, message);
      return { action: 'error', message };
    }
    const lookup = rows[0] || {};
    const noteId = text(lookup.id).trim();
    if (!noteId) {
      await writeError(ctx, LOOKUP_MISS);
      return { action: 'error', message: LOOKUP_MISS };
    }

    const openRes = await call(
      ctx,
      `${ORIGIN}/services/aepsmsope/api/consultation-notes/${encodeURIComponent(noteId)}`,
    );
    if (openRes.status !== 200 || !openRes.json || Array.isArray(openRes.json)) {
      throw new SyncStop(`Apricot consultation note GET returned HTTP ${openRes.status}`);
    }
    if (text(openRes.json.id).trim() !== noteId) {
      throw new SyncStop('Apricot consultation note id did not match the booking lookup');
    }
    if (openRes.json.conTime == null || openRes.json.conTime === '') {
      throw new SyncStop('Apricot consultation note has no conTime');
    }

    const opened = {
      conTime: openRes.json.conTime,
      noteVer: openRes.json.noteVer,
      rxVer: openRes.json.rxVer,
      isDraft: openRes.json.isDraft,
      isNoteDraft: openRes.json.isNoteDraft,
      isRxDraft: openRes.json.isRxDraft,
      hasNote: openRes.json.hasNote,
      clinicId: text(openRes.json.clinicId).trim() || CLINIC_ID,
      noteForText: after,
    };
    const body = saveBody({ id: noteId, code: text(lookup.code).trim() }, opened, link);
    const saveRes = await call(ctx, `${ORIGIN}/services/aepsmsope/api/consultation-notes/savePack`, {
      method: 'POST',
      body,
    });
    if (saveRes.status !== 200) {
      throw new SyncStop(`Apricot savePack returned HTTP ${saveRes.status}`);
    }
    if (!echoed(saveRes.json, soapTexts(after))) {
      throw new SyncStop('Apricot savePack did not echo the SOAP text');
    }
    await writeSuccess(ctx, { id: noteId, code: text(lookup.code).trim() }, after);
    return { action: 'update' };
  } catch (err) {
    if (err && err.name === 'AssertionError') throw err;
    const message = publicMessage(err, password, username);
    await writeError(ctx, message);
    return { action: 'error', message };
  }
}

module.exports = {
  LOOKUP_MISS,
  LOOKUP_MANY,
  syncNoteWrite,
  soapTexts,
  answerTexts,
};
