'use strict';

// NotesOnly appointments sync to Apricot only when practitionerUid is the
// pelvirun@gmail.com login (that uid, or the email itself). Display name is
// not a key. The client push replaces the appointment document, so the Apricot
// id, code, patient id, and last booking object live on
// orgs/{orgId}/appointments/{appointmentId}/apricot/link — a subdoc that
// replacement does not wipe. No GET-by-id was captured; updates resend this
// stored object. shortcut: a client swap keeps the stored Apricot patient,
// captured updates only change the time.

const PRACTITIONER_EMAIL = 'pelvirun@gmail.com';
const CANCELLED = 2;
const ORIGIN = 'https://apricotvita.com';
const CLINIC_ID = '647f0bc1251b76000940892f';
const PRACTITIONER_ID = '6ae5432917568b0009efa9f4';
const BOOKING_TYPE_ID = '6ae7e9fa233dad000926ed9f';
const VISIT_REASON_BY_LABEL = {
  'Physio-MSK': '6af6e25d2c386d0009c57d76',
  'Physio-WH': '6af6e266cde16b0009ed4963',
};
const CREATE_URL = `${ORIGIN}/services/aepsmsope/api/booking-details`;
const UPDATE_URL = `${ORIGIN}/services/aepsmsope/api/booking-details?recurApplyType=0`;
const REMOVE_URL = `${ORIGIN}/services/aepsmsope/api/booking-details/remove?recurApplyType=0`;
const CLAIM_MS = 120000;

let cachedTargetUid = null;

class SyncStop extends Error {
  constructor(message) {
    super(message);
    this.syncStop = true;
  }
}

function resetForTests() {
  cachedTargetUid = null;
}

async function targetUidFor(auth, override) {
  if (override) return override;
  if (cachedTargetUid) return cachedTargetUid;
  if (!auth || typeof auth.getUserByEmail !== 'function') {
    throw new Error('Auth is required to resolve pelvirun@gmail.com');
  }
  const user = await auth.getUserByEmail(PRACTITIONER_EMAIL);
  if (!user || !user.uid) throw new Error('pelvirun@gmail.com has no uid');
  cachedTargetUid = user.uid;
  return user.uid;
}

function matches(appt, uid) {
  if (!appt || !uid) return false;
  const practitioner = String(appt.practitionerUid || '').trim();
  if (!practitioner) return false;
  if (practitioner === uid) return true;
  return practitioner.toLowerCase() === PRACTITIONER_EMAIL;
}

function asDate(value) {
  if (value == null || value === '') return null;
  if (value instanceof Date) return Number.isNaN(value.getTime()) ? null : value;
  if (typeof value.toDate === 'function') {
    const date = value.toDate();
    return date instanceof Date && !Number.isNaN(date.getTime()) ? date : null;
  }
  if (typeof value === 'number' || typeof value === 'string') {
    const date = new Date(value);
    return Number.isNaN(date.getTime()) ? null : date;
  }
  if (typeof value === 'object') {
    const seconds = value.seconds != null ? value.seconds : value._seconds;
    if (typeof seconds === 'number') {
      const nanos = value.nanoseconds || value._nanoseconds || 0;
      return new Date(seconds * 1000 + Math.floor(nanos / 1e6));
    }
  }
  return null;
}

function sameTime(a, b) {
  const left = asDate(a);
  const right = asDate(b);
  if (!left && !right) return true;
  if (!left || !right) return false;
  return left.getTime() === right.getTime();
}

function inactive(appt) {
  if (!appt) return true;
  if (Number(appt.status) === CANCELLED) return true;
  return Boolean(asDate(appt.deletedAt));
}

function nationalPhone(raw) {
  const digits = String(raw || '').replace(/\D/g, '');
  if (digits.startsWith('852') && digits.length === 11) return digits.slice(3);
  return digits;
}

function clientName(client) {
  return [client && client.firstName, client && client.lastName]
    .map((part) => (part == null ? '' : String(part).trim()))
    .filter(Boolean)
    .join(' ');
}

function idOnly(value) {
  if (!value || typeof value !== 'object' || !value.id) return value;
  return { id: value.id };
}

function remarkText(appt) {
  if (!appt || appt.notes == null) return '';
  const text = String(appt.notes);
  return text.trim() ? text : '';
}

function applyRemark(body, appt) {
  const text = remarkText(appt);
  if (text) body.remarkByDoctor = text;
  else delete body.remarkByDoctor;
  return body;
}

function visitReasonsFor(appt) {
  const label = appt && appt.visitReason != null ? String(appt.visitReason).trim() : '';
  const id = VISIT_REASON_BY_LABEL[label];
  return id ? [{ id }] : null;
}

function applyVisitReason(body, appt) {
  const reasons = visitReasonsFor(appt);
  if (reasons) body.visitReasons = reasons;
  else delete body.visitReasons;
  return body;
}

function applyAppointmentFields(body, appt) {
  return applyRemark(applyVisitReason(body, appt), appt);
}

function reshapeBooking(booking, slot) {
  const body = JSON.parse(JSON.stringify(booking));
  body.bookingTime = slot.startIso;
  body.bookingEndTime = slot.endIso;
  body.interval = slot.interval;
  for (const key of ['clinic', 'clinicPatient', 'bookingType', 'practitioner']) {
    if (body[key] && typeof body[key] === 'object') body[key] = idOnly(body[key]);
  }
  if (Array.isArray(body.visitReasons)) {
    body.visitReasons = body.visitReasons.map(idOnly);
  }
  return body;
}

function publicMessage(err, password, username) {
  let message = err && err.message ? String(err.message) : 'Apricot sync failed';
  if (password) message = message.split(password).join('[redacted]');
  if (username) message = message.split(username).join('[redacted]');
  return message.slice(0, 300);
}

const BODY_SNIPPET = 400;

function stepFor(url, method) {
  const path = String(url);
  if (path.includes('/auth/login')) return 'login';
  if (path.includes('/clinic-patients')) return 'patientSearch';
  if (path.includes('/checkClash/')) return 'checkClash';
  if (path.includes('/booking-details/remove')) return 'cancel';
  if (path.includes('/consultation-notes/booking/')) return 'bookingLookup';
  if (path.includes('/consultation-notes/savePack')) return 'savePack';
  if (path.includes('/consultation-notes/')) return 'noteGet';
  if (path.includes('/booking-details')) return method === 'POST' ? 'create' : 'update';
  return 'apricot';
}

function safeUrl(raw) {
  try {
    const url = new URL(String(raw));
    for (const key of [...url.searchParams.keys()]) {
      if (/token|password|cookie|secret/i.test(key)) url.searchParams.set(key, '[redacted]');
    }
    return url.toString();
  } catch {
    return String(raw).split('?')[0];
  }
}

function redactLogText(value, ctx) {
  let text = value == null ? '' : String(value);
  const secrets = [
    ctx && ctx.password,
    ctx && ctx.session && ctx.session.access_token,
    ctx && ctx.session && ctx.session.refresh_token,
  ];
  for (const secret of secrets) {
    if (secret) text = text.split(secret).join('[redacted]');
  }
  text = text.replace(/"(?:access_token|refresh_token|password)"\s*:\s*"[^"]*"/gi, (match) => {
    const key = match.slice(1, match.indexOf('"', 1));
    return `"${key}":"[redacted]"`;
  });
  text = text.replace(/(?:access_token|refresh_token)=[^;\s&"]+/gi, (match) => {
    return match.slice(0, match.indexOf('=')) + '=[redacted]';
  });
  text = text.replace(/Cookie\s*:\s*[^\r\n]+/gi, 'Cookie: [redacted]');
  if (text.length > BODY_SNIPPET) text = text.slice(0, BODY_SNIPPET) + '...';
  return text;
}

function logApricotFailure(ctx, info) {
  const row = {
    step: info.step,
    method: info.method,
    url: redactLogText(safeUrl(info.url), ctx),
    status: info.status,
    body: redactLogText(info.bodyText, ctx),
  };
  if (info.step === 'patientSearch' && info.search) {
    row.search = { name: info.search.name || '', phone: info.search.phone || '' };
  }
  console.error('apricot http', row);
}

function linkRef(db, orgId, appointmentId) {
  return db
    .collection('orgs')
    .doc(orgId)
    .collection('appointments')
    .doc(appointmentId)
    .collection('apricot')
    .doc('link');
}

function sessionRef(db) {
  return db.collection('apricotAuth').doc('session');
}

async function readLink(ctx) {
  const snap = await ctx.linkRef.get();
  return snap.exists ? snap.data() : null;
}

async function writeError(ctx, message) {
  await ctx.linkRef.set(
    {
      error: message,
      creating: false,
      updatedAt: new Date(ctx.now()).toISOString(),
    },
    { merge: true },
  );
}

function readSetCookie(headers) {
  if (headers && typeof headers.getSetCookie === 'function') {
    const list = headers.getSetCookie();
    return Array.isArray(list) ? list : [];
  }
  return [];
}

function applySetCookie(session, lines) {
  for (const line of lines) {
    const first = String(line).split(';', 1)[0];
    const eq = first.indexOf('=');
    if (eq <= 0) continue;
    const name = first.slice(0, eq).trim();
    const value = first.slice(eq + 1).trim();
    if (name === 'access_token' || name === 'refresh_token' || name === 'iat') {
      session[name] = value;
    }
  }
}

function cookieHeader(session) {
  return ['access_token', 'iat', 'refresh_token']
    .filter((name) => session[name])
    .map((name) => `${name}=${session[name]}`)
    .join('; ');
}

async function login(ctx) {
  const res = await ctx.fetch(`${ORIGIN}/auth/login`, {
    method: 'POST',
    headers: { Accept: 'application/json', 'Content-Type': 'application/json' },
    body: JSON.stringify({
      password: ctx.password,
      rememberMe: true,
      username: ctx.username,
    }),
  });
  const text = await res.text();
  let json = null;
  if (text) {
    try {
      json = JSON.parse(text);
    } catch {
      json = null;
    }
  }
  if (json && json.isTwoFA === true) {
    throw new SyncStop('Apricot account requires 2FA; that login path is not captured');
  }
  if (res.status !== 200) {
    logApricotFailure(ctx, {
      step: 'login',
      method: 'POST',
      url: `${ORIGIN}/auth/login`,
      status: res.status,
      bodyText: text,
    });
    throw new SyncStop(`Apricot login returned HTTP ${res.status}`);
  }
  const session = {
    access_token: '',
    refresh_token: '',
    iat: '',
    expiresAtMs: ctx.now(),
  };
  applySetCookie(session, readSetCookie(res.headers));
  if (!session.access_token) {
    throw new SyncStop('Apricot login did not set a session');
  }
  const ttl = json && Number(json.expires_in);
  if (Number.isFinite(ttl) && ttl > 0) session.expiresAtMs = ctx.now() + ttl * 1000;
  ctx.session = session;
  ctx.forceLogin = false;
  await sessionRef(ctx.db).set({
    access_token: session.access_token,
    refresh_token: session.refresh_token,
    iat: session.iat,
    expiresAtMs: session.expiresAtMs,
  });
  return session;
}

async function ensureSession(ctx) {
  if (!ctx.username || !ctx.password) {
    throw new SyncStop('Apricot credentials are not set');
  }
  if (
    !ctx.forceLogin &&
    ctx.session &&
    ctx.session.access_token &&
    ctx.session.expiresAtMs > ctx.now()
  ) {
    return ctx.session;
  }
  if (!ctx.forceLogin) {
    const snap = await sessionRef(ctx.db).get();
    const stored = snap.exists ? snap.data() : null;
    if (stored && stored.access_token && stored.expiresAtMs > ctx.now()) {
      ctx.session = {
        access_token: stored.access_token,
        refresh_token: stored.refresh_token || '',
        iat: stored.iat || '',
        expiresAtMs: stored.expiresAtMs,
      };
      return ctx.session;
    }
  }
  return login(ctx);
}

async function call(ctx, url, { method = 'GET', body, search } = {}) {
  let allowRelogin = true;
  for (;;) {
    const session = await ensureSession(ctx);
    const headers = { Accept: 'application/json' };
    const cookie = cookieHeader(session);
    if (cookie) headers.Cookie = cookie;
    if (body !== undefined) headers['Content-Type'] = 'application/json';
    const res = await ctx.fetch(url, {
      method,
      headers,
      body: body === undefined ? undefined : JSON.stringify(body),
    });
    const text = await res.text();
    let json = null;
    if (text) {
      try {
        json = JSON.parse(text);
      } catch {
        json = null;
      }
    }
    // Apricot sometimes answers a revoked staff cookie with 403 (empty body)
    // instead of 401 — same one-shot re-login as 401. Not 400: that is body
    // validation and would only burn another login.
    if ((res.status === 401 || res.status === 403) && allowRelogin) {
      allowRelogin = false;
      ctx.forceLogin = true;
      ctx.session = null;
      continue;
    }
    ctx.forceLogin = false;
    if (res.status < 200 || res.status >= 300) {
      logApricotFailure(ctx, {
        step: stepFor(url, method),
        method,
        url,
        status: res.status,
        bodyText: text,
        search,
      });
    }
    return { status: res.status, json };
  }
}

async function defaultMinutes(db, orgId, uid) {
  const keys = [`default_appointment_minutes__${uid}`, 'default_appointment_minutes'];
  for (const key of keys) {
    const snap = await db.collection('orgs').doc(orgId).collection('settings').doc(key).get();
    if (!snap.exists) continue;
    const minutes = Number.parseInt(snap.data().value, 10);
    if (minutes > 0) return minutes;
  }
  return 60;
}

/** Org setting `apricot_sync_enabled`. Unset → on (matches historical sync). */
async function isApricotSyncEnabled(db, orgId) {
  if (!db || !orgId) return true;
  const snap = await db
    .collection('orgs')
    .doc(orgId)
    .collection('settings')
    .doc('apricot_sync_enabled')
    .get();
  if (!snap.exists) return true;
  const value = snap.data() && snap.data().value;
  return String(value == null ? '' : value) !== '0';
}

async function slotFor(ctx, appt, uid) {
  const start = asDate(appt.startsAt);
  if (!start) throw new SyncStop('Appointment has no start time');
  let end = asDate(appt.endsAt);
  let interval;
  if (end && end.getTime() > start.getTime()) {
    interval = Math.round((end.getTime() - start.getTime()) / 60000);
  } else {
    interval = await defaultMinutes(ctx.db, ctx.orgId, uid);
    end = new Date(start.getTime() + interval * 60000);
  }
  if (!(interval > 0)) throw new SyncStop('Appointment duration is empty');
  return {
    startIso: start.toISOString(),
    endIso: end.toISOString(),
    interval,
  };
}

function recurBody() {
  return { endType: '0', interval: 1, intervalUnit: 'WEEK', occurrence: 4 };
}

function bookingBody(slot, clinicPatient) {
  return {
    isRecur: false,
    recur: recurBody(),
    bookingTime: slot.startIso,
    bookingEndTime: slot.endIso,
    practitioner: { id: PRACTITIONER_ID },
    bookingType: { id: BOOKING_TYPE_ID },
    clinic: { id: CLINIC_ID },
    clinicPatient,
    interval: slot.interval,
    type: 1,
  };
}

async function checkClash(ctx, slot, bookingId) {
  const url =
    `${ORIGIN}/services/aepsmsope/api/booking-details/checkClash/practitioner/` +
    `${PRACTITIONER_ID}/clinic/${CLINIC_ID}/DOCTOR_LOCATION` +
    `?startTime=${encodeURIComponent(slot.startIso)}` +
    `&endTime=${encodeURIComponent(slot.endIso)}` +
    `&bookingId=${encodeURIComponent(bookingId || '')}`;
  const res = await call(ctx, url);
  if (res.status === 200 && Array.isArray(res.json) && res.json.length === 0) return;
  throw new SyncStop(
    res.status !== 200
      ? `Apricot checkClash returned HTTP ${res.status}; booking was not changed`
      : 'Apricot checkClash was not empty; booking was not changed',
  );
}

async function loadClient(ctx, clientId) {
  if (!clientId) throw new SyncStop('Appointment has no client');
  const snap = await ctx.db.collection('orgs').doc(ctx.orgId).collection('clients').doc(clientId).get();
  if (!snap.exists) throw new SyncStop('Appointment client was not found');
  return snap.data();
}

function nameTokens(value) {
  return String(value || '')
    .trim()
    .toLowerCase()
    .split(/[^a-z0-9\u3400-\u9fff]+/)
    .filter(Boolean);
}

// "Nicholas (Nick)" → given name Nicholas, alternate Nick. The nickname is not required.
function clientGivenNames(value) {
  const alternates = [];
  const plain = String(value || '').replace(/\(([^)]*)\)/g, (_, inner) => {
    const tokens = nameTokens(inner);
    if (tokens.length) alternates.push(tokens);
    return ' ';
  });
  return { given: nameTokens(plain), alternates };
}

function hasAll(tokens, list) {
  return list.length > 0 && list.every((token) => tokens.has(token));
}

// Several phone hits: last name, plus the given name or one parenthetical alternate.
function phoneHitMatchesName(row, client) {
  const first = clientGivenNames(client && client.firstName);
  const last = nameTokens(client && client.lastName);
  if ((!first.given.length && !first.alternates.length) || !last.length || !row) return false;
  const tokens = new Set(
    [row.firstName, row.lastName, row.fullName, row.chiFullName].flatMap(nameTokens),
  );
  if (!hasAll(tokens, last)) return false;
  return hasAll(tokens, first.given) || first.alternates.some((alt) => hasAll(tokens, alt));
}

async function resolvePatient(ctx, client) {
  const phone = nationalPhone(client.phone);
  const name = clientName(client);
  const keyword = phone || name;
  if (!keyword) throw new SyncStop('Client has no phone or name to search in Apricot');
  const url = `${ORIGIN}/services/aepsmsope/api/clinic-patients?keyword=${encodeURIComponent(keyword)}`;
  const res = await call(ctx, url, { search: { name, phone } });
  if (res.status !== 200 || !Array.isArray(res.json)) {
    throw new SyncStop(
      `Apricot patient search returned HTTP ${res.status == null ? 0 : res.status}`,
    );
  }
  if (res.json.length === 1) {
    const id = res.json[0] && res.json[0].id;
    if (!id) throw new SyncStop('Apricot patient match had no id');
    return { id };
  }
  if (res.json.length > 1) {
    if (phone) {
      const named = res.json.filter((row) => phoneHitMatchesName(row, client));
      if (named.length === 1) {
        const id = named[0] && named[0].id;
        if (!id) throw new SyncStop('Apricot patient match had no id');
        return { id };
      }
    }
    throw new SyncStop(
      `${res.json.length} clinic patients matched; not guessing and not creating another`,
    );
  }
  if (!phone || !name) {
    throw new SyncStop('Client needs a name and phone to create an Apricot patient');
  }
  return { phone, name };
}

function patientIdFrom(body) {
  if (!body || typeof body !== 'object') return '';
  return body.cpId || body.cpid || (body.clinicPatient && body.clinicPatient.id) || '';
}

async function saveLink(ctx, body) {
  if (!body || !body.id || !body.code) {
    throw new SyncStop('Apricot booking response had no id or code');
  }
  await ctx.linkRef.set({
    bookingId: body.id,
    bookingCode: body.code,
    patientId: patientIdFrom(body),
    booking: body,
    removed: false,
    error: null,
    creating: false,
    updatedAt: new Date(ctx.now()).toISOString(),
  });
}

async function claimCreate(ctx) {
  const now = ctx.now();
  return ctx.db.runTransaction(async (tx) => {
    const snap = await tx.get(ctx.linkRef);
    const data = snap.exists ? snap.data() : null;
    if (data && data.bookingId) return { ok: false, data };
    const claimedAt = data && data.creatingAt ? Date.parse(data.creatingAt) : NaN;
    if (data && data.creating && Number.isFinite(claimedAt) && now - claimedAt < CLAIM_MS) {
      return { ok: false, busy: true };
    }
    tx.set(
      ctx.linkRef,
      { creating: true, creatingAt: new Date(now).toISOString() },
      { merge: true },
    );
    return { ok: true };
  });
}

async function updateBooking(ctx, link, slot) {
  if (!link.booking || typeof link.booking !== 'object') {
    throw new SyncStop('Apricot booking id is stored but the full booking object is missing');
  }
  await checkClash(ctx, slot, link.bookingId);
  const res = await call(ctx, UPDATE_URL, {
    method: 'PUT',
    body: applyAppointmentFields(reshapeBooking(link.booking, slot), ctx.appt),
  });
  if (res.status !== 200) throw new SyncStop(`Apricot update returned HTTP ${res.status}`);
  await saveLink(ctx, res.json);
  return { action: 'update' };
}

async function createBooking(ctx, appt) {
  const claim = await claimCreate(ctx);
  if (!claim.ok) return { action: 'busy' };
  const client = await loadClient(ctx, appt.clientId);
  const patient = await resolvePatient(ctx, client);
  const slot = ctx.slot;
  await checkClash(ctx, slot, '');
  const clinicPatient = patient.id
    ? { id: patient.id }
    : {
        firstName: patient.name,
        phoneNum: patient.phone,
        privateSetting: { clinics: [], isPrivate: false },
      };
  const body = bookingBody(slot, clinicPatient);
  const res = await call(ctx, CREATE_URL, { method: 'POST', body: applyAppointmentFields(body, appt) });
  if (res.status !== 200) throw new SyncStop(`Apricot create returned HTTP ${res.status}`);
  await saveLink(ctx, res.json);
  return { action: 'create' };
}

async function cancelBooking(ctx) {
  const link = await readLink(ctx);
  if (!link || !link.bookingId || link.removed) return { action: 'nothing-to-cancel' };
  const res = await call(ctx, REMOVE_URL, { method: 'PUT', body: [link.bookingId] });
  if (res.status !== 200) throw new SyncStop(`Apricot cancel returned HTTP ${res.status}`);
  if (res.json && res.json.code != null && String(res.json.code) !== '200') {
    throw new SyncStop('Apricot cancel did not return success');
  }
  await ctx.linkRef.set({
    bookingId: link.bookingId,
    bookingCode: link.bookingCode || '',
    patientId: link.patientId || '',
    booking: link.booking || null,
    removed: true,
    error: null,
    creating: false,
    updatedAt: new Date(ctx.now()).toISOString(),
  });
  return { action: 'cancel' };
}

async function upsertBooking(ctx, appt, uid) {
  ctx.appt = appt;
  ctx.slot = await slotFor(ctx, appt, uid);
  const link = await readLink(ctx);
  if (link && link.bookingId) {
    if (link.removed) {
      throw new SyncStop('Apricot booking was already removed; not creating another');
    }
    return updateBooking(ctx, link, ctx.slot);
  }
  return createBooking(ctx, appt);
}

function healthy(link, slot, appt) {
  if (!link || !link.bookingId || !link.booking || link.error || link.removed || link.creating) {
    return false;
  }
  const start = Date.parse(link.booking.bookingTime);
  const end = Date.parse(link.booking.bookingEndTime);
  if (start !== Date.parse(slot.startIso) || end !== Date.parse(slot.endIso)) return false;
  const stored = link.booking.remarkByDoctor == null ? '' : String(link.booking.remarkByDoctor);
  if (stored !== remarkText(appt)) return false;
  const want = visitReasonsFor(appt);
  const got = Array.isArray(link.booking.visitReasons)
    ? link.booking.visitReasons.map((row) => row && row.id).filter(Boolean)
    : [];
  if (!want) return got.length === 0;
  return got.length === 1 && got[0] === want[0].id;
}

async function syncAppointmentWrite(args) {
  if (!(await isApricotSyncEnabled(args.db, args.orgId))) {
    return { action: 'skip' };
  }
  const uid = await targetUidFor(args.auth, args.targetUid);
  const beforeHit = matches(args.before, uid);
  const afterHit = matches(args.after, uid);
  if (!beforeHit && !afterHit) return { action: 'skip' };

  const username = args.username != null ? args.username : process.env.APRICOT_USERNAME || '';
  const password = args.password != null ? args.password : process.env.APRICOT_PASSWORD || '';
  const ctx = {
    db: args.db,
    fetch: args.fetch || globalThis.fetch,
    now: args.now || Date.now,
    username,
    password,
    orgId: args.orgId,
    appointmentId: args.appointmentId,
    linkRef: linkRef(args.db, args.orgId, args.appointmentId),
    session: null,
    forceLogin: false,
  };

  try {
    if (!args.after || !afterHit || inactive(args.after)) return await cancelBooking(ctx);
    const slot = await slotFor(ctx, args.after, uid);
    if (args.before && matches(args.before, uid) && sameTime(args.before.startsAt, args.after.startsAt) &&
        sameTime(args.before.endsAt, args.after.endsAt)) {
      const link = await readLink(ctx);
      if (healthy(link, slot, args.after)) return { action: 'unchanged' };
    }
    return await upsertBooking(ctx, args.after, uid);
  } catch (err) {
    if (err && err.name === 'AssertionError') throw err;
    const message = publicMessage(err, password, username);
    await writeError(ctx, message);
    return { action: 'error', message };
  }
}

function apricotContext(args) {
  const username = args.username != null ? args.username : process.env.APRICOT_USERNAME || '';
  const password = args.password != null ? args.password : process.env.APRICOT_PASSWORD || '';
  return {
    db: args.db,
    fetch: args.fetch || globalThis.fetch,
    now: args.now || Date.now,
    username,
    password,
    session: null,
    forceLogin: false,
  };
}

module.exports = {
  PRACTITIONER_EMAIL,
  PRACTITIONER_ID,
  CLINIC_ID,
  ORIGIN,
  syncAppointmentWrite,
  reshapeBooking,
  nationalPhone,
  resetForTests,
  apricotContext,
  call,
  publicMessage,
  targetUidFor,
  matches,
  isApricotSyncEnabled,
  SyncStop,
};
