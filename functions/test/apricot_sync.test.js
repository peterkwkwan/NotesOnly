'use strict';

const { describe, it, before, beforeEach } = require('node:test');
const assert = require('node:assert/strict');
const {
  syncAppointmentWrite,
  nationalPhone,
  resetForTests,
  PRACTITIONER_EMAIL,
  isApricotSyncEnabled,
} = require('../apricot_sync');

const ORG = 'org1';
const APPT = 'appt1';
const UID = 'uid-pelvirun';
const LINK = `orgs/${ORG}/appointments/${APPT}/apricot/link`;
const CLIENT = `orgs/${ORG}/clients/client1`;
const PHYSICIAN = '6ae5432917568b0009efa9f4';
const CLINIC = '647f0bc1251b76000940892f';
const BOOKING_TYPE = '6ae7e9fa233dad000926ed9f';
const PHYSIO = '6ae7eae570047c0009d4f005';
const ROS = '6736be053e26ea00093518ea';
const BODY_SNIPPET_LIMIT = 403;
const BOOKING_ID = '6b0d8c95612c0000090e201c';
const BOOKING_CODE = 'BK-20261130-00078';
const PATIENT_ID = '6b03965aeb8f57000a58c4e1';

before(() => {
  process.env.APRICOT_USERNAME = 'fixture-user';
  process.env.APRICOT_PASSWORD = 'fixture-password';
});

beforeEach(() => {
  resetForTests();
});

function ts(iso) {
  const date = new Date(iso);
  return { toDate: () => date };
}

function memoryDb(initial) {
  const docs = new Map(Object.entries(initial || {}));
  function docRef(path) {
    return {
      path,
      collection(name) {
        return collectionRef(`${path}/${name}`);
      },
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
        return docRef(`${path}/${id}`);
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

function clientDoc(overrides) {
  return {
    firstName: 'PETER',
    lastName: 'KWAN',
    phone: '+85260174382',
    ...overrides,
  };
}

function appointment(overrides) {
  return {
    practitionerUid: UID,
    clientId: 'client1',
    startsAt: ts('2026-12-01T08:00:00.000Z'),
    endsAt: ts('2026-12-01T08:45:00.000Z'),
    status: 0,
    deletedAt: null,
    ...overrides,
  };
}

function loginStep(token = 'fixture-access') {
  return {
    url: '/auth/login',
    method: 'POST',
    assert(call) {
      assert.equal(call.headers.Cookie, undefined);
      assert.equal(call.headers.Authorization, undefined);
      assert.deepEqual(call.body, {
        password: 'fixture-password',
        rememberMe: true,
        username: 'fixture-user',
      });
    },
    json: { isTwoFA: false, expires_in: 35988, token_type: 'bearer', scope: 'openid' },
    cookies: [
      `access_token=${token}; Path=/; HttpOnly`,
      'iat=1710000000; Path=/; HttpOnly',
      'refresh_token=fixture-refresh; Path=/; Max-Age=604797; HttpOnly',
    ],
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
      throw new Error(`expected method ${step.method} got ${call.method} ${call.url}`);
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

function createdBooking(overrides) {
  return {
    id: BOOKING_ID,
    code: BOOKING_CODE,
    cpId: PATIENT_ID,
    clinicPatient: { id: PATIENT_ID, code: 'A04621', fullName: 'NICHOLAS WU' },
    bookingTime: '2026-12-01T08:00:00.000Z',
    bookingEndTime: '2026-12-01T08:45:00.000Z',
    interval: 45,
    clinic: { id: CLINIC, name: 'Amber Central' },
    practitioner: { id: PHYSICIAN, name: 'stored from api' },
    bookingType: { id: BOOKING_TYPE, name: 'Physio' },
    visitReasons: [{ id: PHYSIO, name: 'Physio' }],
    type: 1,
    ...overrides,
  };
}

function creates(calls) {
  return calls.filter((call) => call.method === 'POST' && call.url.endsWith('/booking-details'));
}

async function run(db, fetchImpl, opts = {}) {
  return syncAppointmentWrite({
    db,
    fetch: fetchImpl,
    orgId: ORG,
    appointmentId: APPT,
    before: opts.before || null,
    after: opts.after,
    targetUid: Object.prototype.hasOwnProperty.call(opts, 'targetUid') ? opts.targetUid : UID,
    username: opts.username,
    password: opts.password,
    auth: opts.auth,
    now: opts.now || (() => Date.parse('2026-12-01T00:00:00.000Z')),
  });
}

function assertNoSecrets(calls, db) {
  const stored = JSON.stringify([...db.docs.values()]);
  assert.equal(stored.includes('fixture-password'), false);
  assert.equal(stored.includes('fixture-user'), false);
  for (const call of calls) {
    assert.equal(call.headers.Authorization, undefined);
    assert.equal(call.headers.authorization, undefined);
    assert.equal(String(call.url).includes('aepsmssope'), false);
    if (String(call.url).includes('/auth/login')) continue;
    const blob = `${JSON.stringify(call.body || {})} ${JSON.stringify(call.headers)}`;
    assert.equal(blob.includes('fixture-password'), false);
    assert.equal(blob.includes('fixture-user'), false);
  }
}

describe('nationalPhone', () => {
  it('strips Hong Kong country code from E.164', () => {
    assert.equal(nationalPhone('+85260174382'), '60174382');
    assert.equal(nationalPhone('60174382'), '60174382');
    assert.equal(PRACTITIONER_EMAIL, 'pelvirun@gmail.com');
  });
});

describe('syncAppointmentWrite', () => {
  it('skips when apricot_sync_enabled is off; unset defaults on', async () => {
    assert.equal(await isApricotSyncEnabled(memoryDb(), ORG), true);
    assert.equal(
      await isApricotSyncEnabled(
        memoryDb({ [`orgs/${ORG}/settings/apricot_sync_enabled`]: { value: '1' } }),
        ORG,
      ),
      true,
    );
    assert.equal(
      await isApricotSyncEnabled(
        memoryDb({ [`orgs/${ORG}/settings/apricot_sync_enabled`]: { value: '0' } }),
        ORG,
      ),
      false,
    );

    const off = memoryDb({
      [`orgs/${ORG}/settings/apricot_sync_enabled`]: { value: '0' },
      [CLIENT]: clientDoc(),
    });
    const { fetchImpl, calls } = scriptedFetch([]);
    const disabled = await run(off, fetchImpl, { after: appointment() });
    assert.equal(disabled.action, 'skip');
    assert.equal(calls.length, 0);
  });

  it('ignores practitioners other than pelvirun@gmail.com, including the display name Mandy Shum', async () => {
    const db = memoryDb({ [CLIENT]: clientDoc() });
    const { fetchImpl, calls } = scriptedFetch([]);
    const named = await run(db, fetchImpl, {
      after: appointment({ practitionerUid: 'someone-else', notes: 'Mandy Shum' }),
    });
    const labeled = await run(db, fetchImpl, {
      after: appointment({ practitionerUid: 'Mandy Shum' }),
    });
    assert.equal(named.action, 'skip');
    assert.equal(labeled.action, 'skip');
    assert.equal(calls.length, 0);
    assert.equal(db.docs.has(LINK), false);
  });

  it('resolves pelvirun@gmail.com to a uid and does not call Apricot for anyone else', async () => {
    const db = memoryDb();
    const seen = [];
    const auth = {
      async getUserByEmail(email) {
        seen.push(email);
        return { uid: UID };
      },
    };
    const { fetchImpl, calls } = scriptedFetch([]);
    const first = await run(db, fetchImpl, {
      after: appointment({ practitionerUid: 'other-uid' }),
      targetUid: undefined,
      auth,
    });
    const second = await run(db, fetchImpl, {
      after: appointment({ practitionerUid: 'other-uid' }),
      targetUid: undefined,
      auth,
    });
    assert.equal(first.action, 'skip');
    assert.equal(second.action, 'skip');
    assert.deepEqual(seen, ['pelvirun@gmail.com']);
    assert.equal(calls.length, 0);
  });

  it('books a new patient only when the search returns nobody', async () => {
    const db = memoryDb({ [CLIENT]: clientDoc() });
    const msk = '6af6e25d2c386d0009c57d76';
    const { fetchImpl, calls } = scriptedFetch([
      loginStep(),
      { url: '/clinic-patients?keyword=60174382', json: [] },
      { url: '/checkClash/', json: [] },
      {
        url: '/api/booking-details',
        method: 'POST',
        json: createdBooking(),
        assert(call) {
          assert.equal(call.url, 'https://apricotvita.com/services/aepsmsope/api/booking-details');
          assert.equal(call.headers.Authorization, undefined);
          assert.match(call.headers.Cookie, /access_token=fixture-access/);
          assert.deepEqual(call.body, {
            isRecur: false,
            recur: { endType: '0', interval: 1, intervalUnit: 'WEEK', occurrence: 4 },
            bookingTime: '2026-12-01T08:00:00.000Z',
            bookingEndTime: '2026-12-01T08:45:00.000Z',
            practitioner: { id: PHYSICIAN },
            bookingType: { id: BOOKING_TYPE },
            visitReasons: [{ id: msk }],
            clinic: { id: CLINIC },
            clinicPatient: {
              firstName: 'PETER KWAN',
              phoneNum: '60174382',
              privateSetting: { clinics: [], isPrivate: false },
            },
            interval: 45,
            type: 1,
          });
        },
      },
    ]);
    const result = await run(db, fetchImpl, {
      after: appointment({ visitReason: 'Physio-MSK' }),
    });
    assert.equal(result.action, 'create');
    const link = db.docs.get(LINK);
    assert.equal(link.bookingId, BOOKING_ID);
    assert.equal(link.bookingCode, BOOKING_CODE);
    assert.equal(link.patientId, PATIENT_ID);
    assert.equal(link.error, null);
    assert.equal(creates(calls).length, 1);

    const unnamed = memoryDb({
      [CLIENT]: clientDoc({ visitReason: undefined }),
    });
    const plain = scriptedFetch([
      loginStep(),
      { url: 'keyword=60174382', json: [] },
      { url: '/checkClash/', json: [] },
      {
        url: '/api/booking-details',
        method: 'POST',
        json: { id: BOOKING_ID, code: BOOKING_CODE },
        assert(call) {
          assert.equal(Object.prototype.hasOwnProperty.call(call.body, 'visitReasons'), false);
          assert.equal(Object.prototype.hasOwnProperty.call(call.body.clinicPatient, 'id'), false);
        },
      },
    ]);
    const withoutReason = await run(unnamed, plain.fetchImpl, {
      after: appointment({ visitReason: 'Follow up' }),
    });
    assert.equal(withoutReason.action, 'create');
    assert.equal(unnamed.docs.get(LINK).bookingId, BOOKING_ID);
    assert.equal(unnamed.docs.get(LINK).patientId, '');
    assertNoSecrets(calls, db);
  });

  it('creates a booking for the one patient the search returns', async () => {
    const db = memoryDb({ [CLIENT]: clientDoc() });
    const booking = createdBooking();
    const { fetchImpl, calls } = scriptedFetch([
      loginStep(),
      { url: '/clinic-patients?keyword=60174382', json: [{ id: PATIENT_ID }] },
      {
        url: '/checkClash/',
        json: [],
        assert(call) {
          assert.equal(
            call.url,
            'https://apricotvita.com/services/aepsmsope/api/booking-details/checkClash/' +
              `practitioner/${PHYSICIAN}/clinic/${CLINIC}/DOCTOR_LOCATION` +
              '?startTime=2026-12-01T08%3A00%3A00.000Z' +
              '&endTime=2026-12-01T08%3A45%3A00.000Z&bookingId=',
          );
        },
      },
      {
        url: '/api/booking-details',
        method: 'POST',
        json: booking,
        assert(call) {
          assert.equal(call.url, 'https://apricotvita.com/services/aepsmsope/api/booking-details');
          assert.deepEqual(call.body.clinicPatient, { id: PATIENT_ID });
          assert.equal(Object.prototype.hasOwnProperty.call(call.body.clinicPatient, 'firstName'), false);
          assert.match(call.headers.Cookie, /access_token=fixture-access/);
          assert.match(call.headers.Cookie, /iat=1710000000/);
          assert.match(call.headers.Cookie, /refresh_token=fixture-refresh/);
        },
      },
    ]);
    const result = await run(db, fetchImpl, { after: appointment() });
    assert.equal(result.action, 'create');
    const link = db.docs.get(LINK);
    assert.equal(link.bookingId, BOOKING_ID);
    assert.equal(link.bookingCode, BOOKING_CODE);
    assert.equal(link.patientId, PATIENT_ID);
    assert.equal(link.booking.clinic.name, 'Amber Central');
    assert.equal(link.error, null);
    const session = db.docs.get('apricotAuth/session');
    assert.deepEqual(Object.keys(session).sort(), [
      'access_token',
      'expiresAtMs',
      'iat',
      'refresh_token',
    ]);
    assertNoSecrets(calls, db);
  });

  it('reuses one search match and does not send the name again', async () => {
    const db = memoryDb({ [CLIENT]: clientDoc() });
    const { fetchImpl, calls } = scriptedFetch([
      loginStep(),
      { url: 'keyword=60174382', json: [{ id: PATIENT_ID, phoneNum: '60174382' }] },
      { url: '/checkClash/', json: [] },
      { url: '/api/booking-details', method: 'POST', json: createdBooking() },
    ]);
    const result = await run(db, fetchImpl, { after: appointment() });
    assert.equal(result.action, 'create');
    const post = calls.find((call) => call.method === 'POST' && call.url.endsWith('/booking-details'));
    assert.deepEqual(post.body.clinicPatient, { id: PATIENT_ID });
    assert.equal(Object.prototype.hasOwnProperty.call(post.body, 'remarkByDoctor'), false);
  });

  it('sends appointment notes as remarkByDoctor and omits them when empty', async () => {
    const db = memoryDb({ [CLIENT]: clientDoc() });
    const { fetchImpl, calls } = scriptedFetch([
      loginStep(),
      { url: 'keyword=60174382', json: [{ id: PATIENT_ID }] },
      { url: '/checkClash/', json: [] },
      { url: '/api/booking-details', method: 'POST', json: createdBooking() },
    ]);
    const created = await run(db, fetchImpl, {
      after: appointment({ notes: ' Knee pain ' }),
    });
    assert.equal(created.action, 'create');
    assert.equal(creates(calls)[0].body.remarkByDoctor, ' Knee pain ');
    assert.equal(Object.prototype.hasOwnProperty.call(creates(calls)[0].body, 'visitReasons'), false);

    const stored = {
      id: BOOKING_ID,
      code: BOOKING_CODE,
      bookingTime: '2026-12-01T08:00:00.000Z',
      bookingEndTime: '2026-12-01T08:45:00.000Z',
      interval: 45,
      remarkByDoctor: ' Knee pain ',
      clinic: { id: CLINIC },
      clinicPatient: { id: PATIENT_ID },
      visitReasons: [{ id: PHYSIO }],
      bookingType: { id: BOOKING_TYPE },
      practitioner: { id: PHYSICIAN },
      type: 1,
    };
    const updateDb = memoryDb({
      [CLIENT]: clientDoc(),
      [LINK]: {
        bookingId: BOOKING_ID,
        bookingCode: BOOKING_CODE,
        patientId: PATIENT_ID,
        booking: stored,
        removed: false,
        error: null,
      },
    });
    const updateFetch = scriptedFetch([
      loginStep(),
      { url: `bookingId=${BOOKING_ID}`, json: [] },
      {
        url: 'recurApplyType=0',
        method: 'PUT',
        json: { ...stored, remarkByDoctor: undefined },
        assert(call) {
          assert.equal(Object.prototype.hasOwnProperty.call(call.body, 'remarkByDoctor'), false);
          assert.equal(Object.prototype.hasOwnProperty.call(call.body, 'visitReasons'), false);
        },
      },
    ]);
    const cleared = await run(updateDb, updateFetch.fetchImpl, {
      before: appointment({ notes: ' Knee pain ' }),
      after: appointment({ notes: '   ' }),
    });
    assert.equal(cleared.action, 'update');
  });

  it('maps only Physio-MSK and Physio-WH onto visitReasons', async () => {
    const msk = '6af6e25d2c386d0009c57d76';
    const wh = '6af6e266cde16b0009ed4963';
    const db = memoryDb({ [CLIENT]: clientDoc() });
    const { fetchImpl, calls } = scriptedFetch([
      loginStep(),
      { url: 'keyword=60174382', json: [{ id: PATIENT_ID }] },
      { url: '/checkClash/', json: [] },
      { url: '/api/booking-details', method: 'POST', json: createdBooking() },
    ]);
    const created = await run(db, fetchImpl, {
      after: appointment({ visitReason: 'Physio-MSK' }),
    });
    assert.equal(created.action, 'create');
    assert.deepEqual(creates(calls)[0].body.visitReasons, [{ id: msk }]);

    const stored = {
      id: BOOKING_ID,
      code: BOOKING_CODE,
      bookingTime: '2026-12-01T08:00:00.000Z',
      bookingEndTime: '2026-12-01T08:45:00.000Z',
      interval: 45,
      visitReasons: [{ id: msk }],
      clinic: { id: CLINIC },
      clinicPatient: { id: PATIENT_ID },
      bookingType: { id: BOOKING_TYPE },
      practitioner: { id: PHYSICIAN },
      type: 1,
    };
    const updateDb = memoryDb({
      [LINK]: {
        bookingId: BOOKING_ID,
        bookingCode: BOOKING_CODE,
        booking: stored,
        removed: false,
        error: null,
      },
    });
    const updateFetch = scriptedFetch([
      loginStep(),
      { url: `bookingId=${BOOKING_ID}`, json: [] },
      {
        url: 'recurApplyType=0',
        method: 'PUT',
        json: stored,
        assert(call) {
          assert.deepEqual(call.body.visitReasons, [{ id: wh }]);
        },
      },
    ]);
    const moved = await run(updateDb, updateFetch.fetchImpl, {
      before: appointment({ visitReason: 'Physio-MSK' }),
      after: appointment({ visitReason: 'Physio-WH' }),
    });
    assert.equal(moved.action, 'update');

    const customDb = memoryDb({ [CLIENT]: clientDoc() });
    const customFetch = scriptedFetch([
      loginStep(),
      { url: 'keyword=60174382', json: [{ id: PATIENT_ID }] },
      { url: '/checkClash/', json: [] },
      { url: '/api/booking-details', method: 'POST', json: createdBooking() },
    ]);
    const custom = await run(customDb, customFetch.fetchImpl, {
      after: appointment({ visitReason: 'Follow up' }),
    });
    assert.equal(custom.action, 'create');
    assert.equal(
      Object.prototype.hasOwnProperty.call(creates(customFetch.calls)[0].body, 'visitReasons'),
      false,
    );
  });

  it('does not guess when several patients match', async () => {
    const db = memoryDb({ [CLIENT]: clientDoc() });
    const { fetchImpl, calls } = scriptedFetch([
      loginStep(),
      { url: 'keyword=60174382', json: [{ id: 'a' }, { id: 'b' }] },
    ]);
    const result = await run(db, fetchImpl, { after: appointment() });
    assert.equal(result.action, 'error');
    assert.match(db.docs.get(LINK).error, /not guessing/);
    assert.equal(calls.some((call) => call.url.includes('checkClash')), false);
    assert.equal(creates(calls).length, 0);
  });

  it('keeps the one phone hit whose first and last name match', async () => {
    const db = memoryDb({ [CLIENT]: clientDoc() });
    const { fetchImpl, calls } = scriptedFetch([
      loginStep(),
      {
        url: 'keyword=60174382',
        json: [
          { id: 'other', firstName: 'PETER', lastName: 'WONG' },
          { id: PATIENT_ID, fullName: 'KWAN, PETER' },
        ],
      },
      { url: '/checkClash/', json: [] },
      { url: '/api/booking-details', method: 'POST', json: createdBooking() },
    ]);
    const result = await run(db, fetchImpl, { after: appointment() });
    assert.equal(result.action, 'create');
    const post = creates(calls)[0];
    assert.deepEqual(post.body.clinicPatient, { id: PATIENT_ID });
    assert.equal(calls.filter((call) => call.url.includes('clinic-patients')).length, 1);
  });

  it('keeps Nicholas Wu when the same phone also returns Natalie Rebecca Wu', async () => {
    const db = memoryDb({
      [CLIENT]: clientDoc({
        firstName: 'Nicholas (Nick)',
        lastName: 'Wu',
        phone: '+85251939020',
      }),
    });
    const { fetchImpl, calls } = scriptedFetch([
      loginStep(),
      {
        url: 'keyword=51939020',
        json: [
          { id: 'natalie', firstName: 'Natalie Rebecca', lastName: 'Wu', fullName: 'WU, NATALIE REBECCA' },
          { id: PATIENT_ID, firstName: 'Nicholas', lastName: 'Wu', fullName: 'WU, NICHOLAS' },
        ],
      },
      { url: '/checkClash/', json: [] },
      { url: '/api/booking-details', method: 'POST', json: createdBooking() },
    ]);
    const result = await run(db, fetchImpl, { after: appointment() });
    assert.equal(result.action, 'create');
    assert.deepEqual(creates(calls)[0].body.clinicPatient, { id: PATIENT_ID });
  });

  it('still fails when more than one phone hit matches the name', async () => {
    const db = memoryDb({ [CLIENT]: clientDoc() });
    const { fetchImpl, calls } = scriptedFetch([
      loginStep(),
      {
        url: 'keyword=60174382',
        json: [
          { id: 'a', firstName: 'Peter', lastName: 'Kwan' },
          { id: 'b', fullName: 'peter kwan' },
        ],
      },
    ]);
    const result = await run(db, fetchImpl, { after: appointment() });
    assert.equal(result.action, 'error');
    assert.match(result.message, /2 clinic patients matched/);
    assert.equal(creates(calls).length, 0);
  });

  it('stops when the staff account requires 2FA', async () => {
    const db = memoryDb({ [CLIENT]: clientDoc() });
    const { fetchImpl, calls } = scriptedFetch([
      {
        url: '/auth/login',
        method: 'POST',
        json: { isTwoFA: true },
      },
    ]);
    const result = await run(db, fetchImpl, { after: appointment() });
    assert.equal(result.action, 'error');
    assert.match(result.message, /2FA/);
    assert.equal(calls.length, 1);
    assert.equal(db.docs.has('apricotAuth/session'), false);
  });

  it('signs in again after a 401 and does not invent a refresh call', async () => {
    const db = memoryDb({ [CLIENT]: clientDoc() });
    const { fetchImpl, calls } = scriptedFetch([
      loginStep('fixture-access-a'),
      { url: 'keyword=60174382', status: 401, json: null },
      loginStep('fixture-access-b'),
      { url: 'keyword=60174382', json: [{ id: PATIENT_ID }] },
      { url: '/checkClash/', json: [] },
      { url: '/api/booking-details', method: 'POST', json: createdBooking() },
    ]);
    const result = await run(db, fetchImpl, { after: appointment() });
    assert.equal(result.action, 'create');
    const logins = calls.filter((call) => call.url.includes('/auth/login'));
    assert.equal(logins.length, 2);
    const searches = calls.filter((call) => call.url.includes('clinic-patients'));
    assert.match(searches[1].headers.Cookie, /access_token=fixture-access-b/);
    assert.equal(calls.some((call) => call.url.includes('refresh')), false);
  });

  it('signs in again after a 403 once, then surfaces a second 403', async () => {
    const db = memoryDb({ [CLIENT]: clientDoc() });
    const { fetchImpl, calls } = scriptedFetch([
      loginStep('fixture-access-a'),
      { url: 'keyword=60174382', status: 403, json: null },
      loginStep('fixture-access-b'),
      { url: 'keyword=60174382', status: 403, json: null },
    ]);
    const result = await run(db, fetchImpl, { after: appointment() });
    assert.equal(result.action, 'error');
    assert.match(result.message, /patient search returned HTTP 403/);
    const logins = calls.filter((call) => call.url.includes('/auth/login'));
    assert.equal(logins.length, 2);
    const searches = calls.filter((call) => call.url.includes('clinic-patients'));
    assert.equal(searches.length, 2);
    assert.match(searches[1].headers.Cookie, /access_token=fixture-access-b/);
    assert.equal(calls.some((call) => call.url.includes('refresh')), false);
  });

  it('does not create again when the link already has a booking id', async () => {
    const stored = {
      id: '6b0edc3c612c9000090fd88d',
      code: 'BK-20261201-00078',
      cpid: '6b0edc3c612c9000090fd88b',
      clinic: { id: CLINIC, name: 'Amber Central' },
      clinicPatient: { id: '6b0edc3c612c9000090fd88b', firstName: 'PETER KWAN' },
      visitReasons: [{ id: ROS, name: 'ROS' }],
      bookingType: { id: BOOKING_TYPE, name: 'Physio' },
      practitioner: { id: PHYSICIAN, name: 'stored from api' },
      bookingTime: '2026-12-01T07:00:00.000Z',
      bookingEndTime: '2026-12-01T07:45:00.000Z',
      interval: 45,
      recur: {
        recurId: '',
        recurGroupId: '',
        interval: 1,
        intervalUnit: 'WEEK',
        endType: '0',
        occurrence: 4,
      },
      type: 1,
    };
    const db = memoryDb({
      [CLIENT]: clientDoc(),
      [LINK]: {
        bookingId: stored.id,
        bookingCode: stored.code,
        patientId: stored.cpid,
        booking: stored,
        removed: false,
        error: null,
      },
    });
    const updated = {
      ...stored,
      bookingTime: '2026-12-01T08:00:00.000Z',
      bookingEndTime: '2026-12-01T08:45:00.000Z',
      clinic: { id: CLINIC },
    };
    delete updated.visitReasons;
    const { fetchImpl, calls } = scriptedFetch([
      loginStep(),
      {
        url: `bookingId=${stored.id}`,
        json: [],
      },
      {
        url: 'recurApplyType=0',
        method: 'PUT',
        json: updated,
        assert(call) {
          assert.equal(
            call.url,
            'https://apricotvita.com/services/aepsmsope/api/booking-details?recurApplyType=0',
          );
          assert.equal(call.body.id, stored.id);
          assert.equal(call.body.code, stored.code);
          assert.equal(call.body.bookingTime, '2026-12-01T08:00:00.000Z');
          assert.equal(call.body.bookingEndTime, '2026-12-01T08:45:00.000Z');
          assert.equal(call.body.interval, 45);
          assert.deepEqual(call.body.clinic, { id: CLINIC });
          assert.deepEqual(call.body.clinicPatient, { id: stored.cpid });
          assert.deepEqual(call.body.practitioner, { id: PHYSICIAN });
          assert.deepEqual(call.body.bookingType, { id: BOOKING_TYPE });
          assert.equal(Object.prototype.hasOwnProperty.call(call.body, 'visitReasons'), false);
          assert.deepEqual(call.body.recur, stored.recur);
        },
      },
    ]);
    const before = appointment({
      startsAt: ts('2026-12-01T07:00:00.000Z'),
      endsAt: ts('2026-12-01T07:45:00.000Z'),
    });
    const after = appointment();
    const result = await run(db, fetchImpl, { before, after });
    assert.equal(result.action, 'update');
    assert.equal(creates(calls).length, 0);
    assert.equal(db.docs.get(LINK).booking.bookingTime, '2026-12-01T08:00:00.000Z');
    assert.equal(db.docs.get(LINK).bookingCode, stored.code);

    const again = scriptedFetch([]);
    const second = await run(db, again.fetchImpl, { before: after, after });
    assert.equal(second.action, 'unchanged');
    assert.equal(again.calls.length, 0);
  });

  it('uses the default duration when endsAt is missing', async () => {
    const db = memoryDb({
      [CLIENT]: clientDoc(),
      [`orgs/${ORG}/settings/default_appointment_minutes__${UID}`]: { value: '45' },
    });
    const { fetchImpl, calls } = scriptedFetch([
      loginStep(),
      { url: 'keyword=60174382', json: [{ id: PATIENT_ID }] },
      { url: '/checkClash/', json: [] },
      { url: '/api/booking-details', method: 'POST', json: createdBooking() },
    ]);
    const result = await run(db, fetchImpl, {
      after: appointment({ endsAt: null }),
    });
    assert.equal(result.action, 'create');
    const post = creates(calls)[0];
    assert.equal(post.body.interval, 45);
    assert.equal(post.body.bookingEndTime, '2026-12-01T08:45:00.000Z');
  });

  it('cancels with the stored id and does nothing when there is no id', async () => {
    const db = memoryDb({
      [LINK]: { bookingId: '6b0ed658b0865b000983dd96', bookingCode: 'BK-20261201-00001', booking: { id: '6b0ed658b0865b000983dd96' } },
    });
    const { fetchImpl, calls } = scriptedFetch([
      loginStep(),
      {
        url: '/booking-details/remove?recurApplyType=0',
        method: 'PUT',
        json: { code: '200', message: 'SUCCESS' },
        assert(call) {
          assert.deepEqual(call.body, ['6b0ed658b0865b000983dd96']);
        },
      },
    ]);
    const cancelled = await run(db, fetchImpl, {
      before: appointment(),
      after: appointment({ status: 2 }),
    });
    assert.equal(cancelled.action, 'cancel');
    assert.equal(db.docs.get(LINK).removed, true);
    assert.equal(db.docs.get(LINK).bookingId, '6b0ed658b0865b000983dd96');
    assertNoSecrets(calls, db);

    const noId = memoryDb({ [CLIENT]: clientDoc() });
    const quiet = scriptedFetch([]);
    const skipped = await run(noId, quiet.fetchImpl, {
      after: appointment({ status: 2 }),
    });
    assert.equal(skipped.action, 'nothing-to-cancel');
    assert.equal(quiet.calls.length, 0);

    const deleted = memoryDb({
      [LINK]: { bookingId: '6b0ed658b0865b000983dd96', booking: { id: '6b0ed658b0865b000983dd96' } },
    });
    const delFetch = scriptedFetch([
      loginStep(),
      { url: '/remove?recurApplyType=0', method: 'PUT', json: { code: '200', message: 'SUCCESS' } },
    ]);
    const hard = await run(deleted, delFetch.fetchImpl, { before: appointment(), after: null });
    assert.equal(hard.action, 'cancel');

    const softDb = memoryDb({
      [LINK]: { bookingId: '6b0ed658b0865b000983dd96', booking: { id: '6b0ed658b0865b000983dd96' } },
    });
    const softFetch = scriptedFetch([
      loginStep(),
      { url: '/remove?recurApplyType=0', method: 'PUT', json: { code: '200', message: 'SUCCESS' } },
    ]);
    const soft = await run(softDb, softFetch.fetchImpl, {
      before: appointment(),
      after: appointment({ deletedAt: ts('2026-12-01T09:00:00.000Z') }),
    });
    assert.equal(soft.action, 'cancel');
  });

  it('cancels when the appointment leaves pelvirun and does not book the new practitioner', async () => {
    const db = memoryDb({
      [LINK]: { bookingId: BOOKING_ID, bookingCode: BOOKING_CODE, booking: { id: BOOKING_ID } },
    });
    const { fetchImpl, calls } = scriptedFetch([
      loginStep(),
      { url: '/remove?', method: 'PUT', json: { code: '200', message: 'SUCCESS' } },
    ]);
    const result = await run(db, fetchImpl, {
      before: appointment(),
      after: appointment({ practitionerUid: 'other-uid' }),
    });
    assert.equal(result.action, 'cancel');
    assert.equal(creates(calls).length, 0);
  });

  it('matches the login email when practitionerUid is pelvirun@gmail.com', async () => {
    const db = memoryDb({ [CLIENT]: clientDoc() });
    const { fetchImpl } = scriptedFetch([
      loginStep(),
      { url: 'keyword=60174382', json: [{ id: PATIENT_ID }] },
      { url: '/checkClash/', json: [] },
      { url: '/api/booking-details', method: 'POST', json: createdBooking() },
    ]);
    const result = await run(db, fetchImpl, {
      after: appointment({ practitionerUid: 'pelvirun@gmail.com' }),
      targetUid: 'different-uid',
    });
    assert.equal(result.action, 'create');
  });

  it('does not create when checkClash is not an empty list', async () => {
    const db = memoryDb({ [CLIENT]: clientDoc() });
    const { fetchImpl, calls } = scriptedFetch([
      loginStep(),
      { url: 'keyword=60174382', json: [{ id: PATIENT_ID }] },
      { url: '/checkClash/', json: [{ id: 'taken' }] },
    ]);
    const result = await run(db, fetchImpl, { after: appointment() });
    assert.equal(result.action, 'error');
    assert.match(result.message, /checkClash was not empty/);
    assert.equal(creates(calls).length, 0);
    assert.equal(db.docs.get(LINK).creating, false);
  });

  it('refuses a second create while a claim is fresh, then steals a stale claim', async () => {
    const now = Date.parse('2026-12-01T00:00:00.000Z');
    const busyDb = memoryDb({
      [CLIENT]: clientDoc(),
      [LINK]: { creating: true, creatingAt: new Date(now).toISOString() },
    });
    const busyFetch = scriptedFetch([]);
    const busy = await run(busyDb, busyFetch.fetchImpl, { after: appointment(), now: () => now });
    assert.equal(busy.action, 'busy');
    assert.equal(busyFetch.calls.length, 0);

    const staleDb = memoryDb({
      [CLIENT]: clientDoc(),
      [LINK]: { creating: true, creatingAt: new Date(now - 10 * 60 * 1000).toISOString() },
    });
    const staleFetch = scriptedFetch([
      loginStep(),
      { url: 'keyword=60174382', json: [{ id: PATIENT_ID }] },
      { url: '/checkClash/', json: [] },
      { url: '/api/booking-details', method: 'POST', json: createdBooking() },
    ]);
    const stolen = await run(staleDb, staleFetch.fetchImpl, { after: appointment(), now: () => now });
    assert.equal(stolen.action, 'create');
  });

  it('does not call Apricot when credentials are missing', async () => {
    const db = memoryDb({ [CLIENT]: clientDoc() });
    const { fetchImpl, calls } = scriptedFetch([]);
    const result = await run(db, fetchImpl, {
      after: appointment(),
      username: '',
      password: '',
    });
    assert.equal(result.action, 'error');
    assert.match(result.message, /credentials/);
    assert.equal(calls.length, 0);
    assert.equal(JSON.stringify(db.docs.get(LINK)).includes('fixture-password'), false);
  });

  it('does not create a patient when search by name finds nobody and there is no phone', async () => {
    const db = memoryDb({
      [CLIENT]: clientDoc({ phone: '', firstName: 'PETER', lastName: 'KWAN' }),
    });
    const { fetchImpl, calls } = scriptedFetch([
      loginStep(),
      { url: 'keyword=PETER%20KWAN', json: [] },
    ]);
    const result = await run(db, fetchImpl, { after: appointment() });
    assert.equal(result.action, 'error');
    assert.equal(result.message, 'Client needs a name and phone to create an Apricot patient');
    assert.equal(creates(calls).length, 0);
  });

  it('logs a patient search failure without secrets', async () => {
    const db = memoryDb({ [CLIENT]: clientDoc() });
    const logged = [];
    const original = console.error;
    console.error = (...args) => logged.push(args);
    const deniedBody = {
      message: 'denied access_token=fixture-access refresh_token=fixture-refresh',
      password: 'fixture-password',
      cookie: 'Cookie: access_token=fixture-access; refresh_token=fixture-refresh',
      pad: 'x'.repeat(500),
    };
    try {
      const { fetchImpl } = scriptedFetch([
        loginStep(),
        { url: 'keyword=60174382', status: 403, json: deniedBody },
        loginStep('fixture-access-b'),
        { url: 'keyword=60174382', status: 403, json: deniedBody },
      ]);
      const result = await run(db, fetchImpl, { after: appointment() });
      assert.equal(result.action, 'error');
      assert.equal(result.message, 'Apricot patient search returned HTTP 403');
      assert.equal(db.docs.get(LINK).error, result.message);
      const row = logged.find((args) => args[0] === 'apricot http')[1];
      assert.equal(row.step, 'patientSearch');
      assert.equal(row.method, 'GET');
      assert.equal(row.status, 403);
      assert.match(row.url, /\/clinic-patients\?keyword=60174382$/);
      assert.deepEqual(row.search, { name: 'PETER KWAN', phone: '60174382' });
      assert.ok(row.body.length <= BODY_SNIPPET_LIMIT);
      const dumped = JSON.stringify(row);
      assert.equal(dumped.includes('fixture-password'), false);
      assert.equal(dumped.includes('fixture-access'), false);
      assert.equal(dumped.includes('fixture-refresh'), false);
      assert.match(row.body, /Cookie: \[redacted\]/);
    } finally {
      console.error = original;
    }
  });
});
