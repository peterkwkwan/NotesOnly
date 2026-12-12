'use strict';

const { describe, it, before, beforeEach } = require('node:test');
const assert = require('node:assert/strict');
const { resetForTests } = require('../apricot_sync');
const { syncNoteWrite, LOOKUP_MISS, LOOKUP_MANY } = require('../apricot_soap');

const ORG = 'org1';
const NOTE = 'note1';
const APPT = 'appt1';
const UID = 'uid-pelvirun';
const NOTE_LINK = `orgs/${ORG}/notes/${NOTE}/apricot/link`;
const APPT_LINK = `orgs/${ORG}/appointments/${APPT}/apricot/link`;
const BOOKING_ID = '6b102c34e7d15d000974522f';
const NOTE_ID = '6b102c3be7d15d0009745231';
const NOTE_CODE = 'CN-20261202-00056';
const PATIENT_ID = 'patient-1';
const PRACTITIONER_ID = '6ae5432917568b0009efa9f4';
const CLINIC_ID = '647f0bc1251b76000940892f';
const TEMPLATE_ID = '6b06519084696f0009264f7a';
const SECTION_ID = '6b06519084696f0009264f75';
const QUESTION_IDS = [
  '6b06565884696f00092658dc',
  '6b06565884696f00092658dd',
  '6b06565884696f00092658de',
  '6b06565884696f00092658df',
  '6b06565884696f00092658e0',
];

before(() => {
  process.env.APRICOT_USERNAME = 'fixture-user';
  process.env.APRICOT_PASSWORD = 'fixture-password';
});

beforeEach(() => {
  resetForTests();
});

function memoryDb(initial) {
  const docs = new Map(Object.entries(initial || {}));
  function docRef(path) {
    return {
      path,
      async get() {
        const data = docs.get(path);
        return {
          exists: data !== undefined,
          data() {
            return data && { ...data };
          },
        };
      },
      async set(data, opts) {
        const prev = docs.get(path);
        docs.set(path, opts && opts.merge && prev ? { ...prev, ...data } : { ...data });
      },
    };
  }
  function collectionRef(path) {
    return {
      doc(id) {
        return {
          ...docRef(`${path}/${id}`),
          collection(name) {
            return collectionRef(`${path}/${id}/${name}`);
          },
        };
      },
    };
  }
  return {
    docs,
    collection(name) {
      return collectionRef(name);
    },
    async runTransaction(fn) {
      return fn({
        get: (ref) => ref.get(),
        set: (ref, data, opts) => ref.set(data, opts),
      });
    },
  };
}

function scriptedFetch(steps) {
  const calls = [];
  let index = 0;
  const fetchImpl = async (url, init = {}) => {
    const call = {
      url: String(url),
      method: init.method || 'GET',
      headers: init.headers || {},
      body: init.body ? JSON.parse(init.body) : undefined,
    };
    calls.push(call);
    const step = steps[index];
    index += 1;
    if (!step) throw new Error(`unexpected ${call.method} ${call.url}`);
    if (step.url && !call.url.includes(step.url)) {
      throw new Error(`expected ${step.url} got ${call.method} ${call.url}`);
    }
    if (step.method && step.method !== call.method) {
      throw new Error(`expected method ${step.method} got ${call.method}`);
    }
    if (step.assert) step.assert(call);
    const json = Object.prototype.hasOwnProperty.call(step, 'json') ? step.json : {};
    return {
      status: step.status || 200,
      headers: { getSetCookie: () => step.cookies || [] },
      async text() {
        return json == null ? '' : JSON.stringify(json);
      },
    };
  };
  return { fetchImpl, calls };
}

function loginStep() {
  return {
    url: '/auth/login',
    method: 'POST',
    json: { isTwoFA: false, expires_in: 35988 },
    cookies: [
      'access_token=fixture-access; Path=/; HttpOnly',
      'iat=1710000000; Path=/; HttpOnly',
      'refresh_token=fixture-refresh; Path=/; Max-Age=604797; HttpOnly',
    ],
  };
}

function note(overrides) {
  return {
    practitionerUid: UID,
    appointmentId: APPT,
    status: 1,
    deletedAt: null,
    subjective: 'S text',
    objective: 'O text',
    assessment: 'A text',
    plan: 'P text',
    addendum: '{"ignored":true}',
    ...overrides,
  };
}

function bookingLink() {
  return {
    bookingId: BOOKING_ID,
    patientId: PATIENT_ID,
    removed: false,
    booking: {
      practitioner: { id: PRACTITIONER_ID, name: 'stored from api' },
      clinic: { id: CLINIC_ID, name: 'Amber Central' },
    },
  };
}

function openedNote(overrides) {
  return {
    id: NOTE_ID,
    code: NOTE_CODE,
    bookingId: BOOKING_ID,
    conTime: '2026-12-02T02:00:00.000Z',
    noteVer: 0,
    rxVer: 0,
    isDraft: true,
    isNoteDraft: true,
    isRxDraft: true,
    hasNote: false,
    clinicId: CLINIC_ID,
    patient: { hkid: 'A123456(7)', phone: '99998888', address: 'secret road' },
    clinic: { id: CLINIC_ID, name: 'Amber Central', address: 'secret road' },
    ...overrides,
  };
}

function run(db, fetchImpl, after, extra) {
  return syncNoteWrite({
    db,
    fetch: fetchImpl,
    orgId: ORG,
    noteId: NOTE,
    targetUid: UID,
    now: () => Date.parse('2026-12-02T03:00:00.000Z'),
    after,
    ...extra,
  });
}

describe('syncNoteWrite', () => {
  it('skips when apricot_sync_enabled is off', async () => {
    const db = memoryDb({
      [`orgs/${ORG}/settings/apricot_sync_enabled`]: { value: '0' },
      [APPT_LINK]: bookingLink(),
    });
    const { fetchImpl, calls } = scriptedFetch([]);
    const result = await run(db, fetchImpl, note());
    assert.equal(result.action, 'skip');
    assert.equal(calls.length, 0);
  });

  it('updates one looked-up note and does not store the patient', async () => {
    const db = memoryDb({ [APPT_LINK]: bookingLink() });
    let sent;
    const { fetchImpl, calls } = scriptedFetch([
      loginStep(),
      { url: `booking/${BOOKING_ID}?target=note`, json: [{ id: NOTE_ID, code: NOTE_CODE }] },
      { url: `/consultation-notes/${NOTE_ID}`, json: openedNote() },
      {
        url: 'savePack',
        method: 'POST',
        assert(call) {
          sent = call.body;
          assert.equal(call.headers.Authorization, undefined);
          assert.match(call.headers.Cookie, /access_token=fixture-access/);
        },
        get json() {
          const saved = JSON.parse(JSON.stringify(sent.consultationNote));
          saved.hasNote = true;
          saved.isDraft = false;
          saved.isNoteDraft = false;
          saved.noteVer = 1;
          saved.conTime = '2026-12-02T03:00:00.000Z';
          saved.bookingDetail = { id: BOOKING_ID, hasNote: true };
          saved.patient = { hkid: 'A123456(7)' };
          return { consultationNote: saved, isUpdateNote: true };
        },
      },
    ]);
    const result = await run(db, fetchImpl, note());
    assert.equal(result.action, 'update');
    const body = sent.consultationNote;
    assert.equal(body.id, NOTE_ID);
    assert.equal(body.code, NOTE_CODE);
    assert.equal(body.bookingId, BOOKING_ID);
    assert.equal(body.hasNote, false);
    assert.equal(body.complaints, '');
    assert.equal(body.findings, '');
    assert.equal(body.diagnosis, '');
    assert.equal(body.actions, '');
    assert.deepEqual(body.clinicPatient, { id: PATIENT_ID });
    assert.deepEqual(body.practitioner, { id: PRACTITIONER_ID });
    assert.deepEqual(body.clinic, { id: CLINIC_ID });
    assert.deepEqual(body.bookingDetail, { id: BOOKING_ID });
    assert.equal(JSON.stringify(body).includes('A123456'), false);
    assert.equal(JSON.stringify(body).includes('addendum'), false);
    const texts = body.storedTemplate.sections[0].questions.map((q) => q.answer.text);
    assert.deepEqual(texts, ['S text', 'O text', 'A text', 'P text', '']);
    assert.deepEqual(
      body.storedTemplate.sections[0].questions.map((q) => q.id),
      QUESTION_IDS,
    );
    assert.equal(body.storedTemplate.sectionIndex, 0);
    assert.equal(body.storedTemplate.id, TEMPLATE_ID);
    assert.equal(body.storedTemplate.code, 'CNT00014');
    assert.equal(body.storedTemplate.sections[0].id, SECTION_ID);
    assert.equal(body.latestTemplate.sectionIndex, undefined);
    assert.deepEqual(
      body.latestTemplate.sections[0].questions.map((q) => q.answer.text),
      ['', '', '', '', ''],
    );
    assert.equal(sent.isUpdateNote, true);
    const link = db.docs.get(NOTE_LINK);
    assert.equal(link.noteId, NOTE_ID);
    assert.equal(link.noteCode, NOTE_CODE);
    assert.equal(link.hasNote, true);
    assert.equal(link.error, null);
    assert.equal(JSON.stringify(link).includes('A123456'), false);
    assert.equal(JSON.stringify(link).includes('patient'), false);
    assert.equal(calls.some((call) => call.url.includes('clinic-patients')), false);
    assert.equal(calls.some((call) => call.url.includes('booking-details')), false);

    const again = scriptedFetch([]);
    const second = await run(db, again.fetchImpl, note());
    assert.equal(second.action, 'unchanged');
    assert.equal(again.calls.length, 0);
  });

  it('does not call savePack when the lookup is empty or has no id', async () => {
    const db = memoryDb({ [APPT_LINK]: bookingLink() });
    const { fetchImpl, calls } = scriptedFetch([
      loginStep(),
      { url: '?target=note', json: [] },
    ]);
    const result = await run(db, fetchImpl, note());
    assert.equal(result.action, 'error');
    assert.equal(result.message, LOOKUP_MISS);
    assert.equal(db.docs.get(NOTE_LINK).error, LOOKUP_MISS);
    assert.equal(calls.some((call) => call.url.includes('savePack')), false);
    assert.equal(calls.some((call) => call.url.endsWith(`/consultation-notes/${NOTE_ID}`)), false);

    const noId = memoryDb({ [APPT_LINK]: bookingLink() });
    const second = scriptedFetch([
      loginStep(),
      { url: '?target=note', json: [{}] },
    ]);
    const missed = await run(noId, second.fetchImpl, note());
    assert.equal(missed.message, LOOKUP_MISS);
    assert.equal(second.calls.some((call) => call.url.includes('savePack')), false);
  });

  it('does not pick among several notes', async () => {
    const db = memoryDb({ [APPT_LINK]: bookingLink() });
    const { fetchImpl, calls } = scriptedFetch([
      loginStep(),
      { url: '?target=note', json: [{ id: NOTE_ID }, { id: 'other' }] },
    ]);
    const result = await run(db, fetchImpl, note());
    assert.equal(result.message, LOOKUP_MANY);
    assert.equal(db.docs.get(NOTE_LINK).error, LOOKUP_MANY);
    assert.equal(calls.some((call) => call.url.includes('savePack')), false);
  });

  it('skips drafts, other practitioners, and appointments that are not synced', async () => {
    const db = memoryDb({ [APPT_LINK]: bookingLink() });
    const { fetchImpl, calls } = scriptedFetch([]);
    assert.equal((await run(db, fetchImpl, note({ status: 0 }))).action, 'skip');
    assert.equal((await run(db, fetchImpl, note({ practitionerUid: 'someone-else' }))).action, 'skip');
    assert.equal((await run(db, fetchImpl, note({ deletedAt: '2026-12-02T00:00:00.000Z' }))).action, 'skip');
    assert.equal((await run(db, fetchImpl, note({ appointmentId: '' }))).action, 'skip');
    const removed = memoryDb({
      [APPT_LINK]: { ...bookingLink(), removed: true },
    });
    assert.equal((await run(removed, fetchImpl, note())).action, 'skip');
    assert.equal(calls.length, 0);
    assert.equal(db.docs.get(NOTE_LINK), undefined);
  });

  it('records a savePack failure and does not treat hasNote false as success', async () => {
    const db = memoryDb({ [APPT_LINK]: bookingLink() });
    const { fetchImpl } = scriptedFetch([
      loginStep(),
      { url: '?target=note', json: [{ id: NOTE_ID, code: NOTE_CODE }] },
      { url: `/consultation-notes/${NOTE_ID}`, json: openedNote() },
      {
        url: 'savePack',
        method: 'POST',
        json: {
          consultationNote: {
            id: NOTE_ID,
            hasNote: false,
            storedTemplate: {
              sections: [
                {
                  questions: QUESTION_IDS.map((id, index) => ({
                    id,
                    answer: { text: ['S text', 'O text', 'A text', 'P text', ''][index] },
                  })),
                },
              ],
            },
          },
          isUpdateNote: true,
        },
      },
    ]);
    const result = await run(db, fetchImpl, note());
    assert.equal(result.action, 'error');
    assert.match(result.message, /did not echo/);
    assert.equal(db.docs.get(NOTE_LINK).noteId, undefined);
    assert.match(db.docs.get(NOTE_LINK).error, /did not echo/);
  });

  it('logs a savePack HTTP failure without tokens', async () => {
    const logged = [];
    const original = console.error;
    console.error = (...args) => logged.push(args);
    try {
      const db = memoryDb({ [APPT_LINK]: bookingLink() });
      const { fetchImpl } = scriptedFetch([
        loginStep(),
        { url: '?target=note', json: [{ id: NOTE_ID, code: NOTE_CODE }] },
        { url: `/consultation-notes/${NOTE_ID}`, json: openedNote() },
        {
          url: 'savePack',
          method: 'POST',
          status: 500,
          json: { message: 'nope', access_token: 'fixture-access', password: 'fixture-password' },
        },
      ]);
      const result = await run(db, fetchImpl, note());
      assert.equal(result.action, 'error');
      assert.equal(result.message, 'Apricot savePack returned HTTP 500');
      const row = logged.find((args) => args[0] === 'apricot http')[1];
      assert.equal(row.step, 'savePack');
      assert.equal(row.method, 'POST');
      assert.equal(row.status, 500);
      assert.match(row.url, /\/consultation-notes\/savePack$/);
      const dumped = JSON.stringify(row);
      assert.equal(dumped.includes('fixture-password'), false);
      assert.equal(dumped.includes('fixture-access'), false);
    } finally {
      console.error = original;
    }
  });
});
