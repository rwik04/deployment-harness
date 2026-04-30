import http from 'k6/http';
import { fail, sleep } from 'k6';
import { BASE_URL, AUTH_TOKEN, defaultHeaders, QUERIER_CHAT_ID, MODELER_CHAT_ID, FORECASTOR_CHAT_ID, MODELER_FILE_IDS } from '../config.js';

// k6's open() must run in init context (top-level of the module). Reading
// the fixture into a binary buffer here lets bootstrapAnalysisFile() reuse
// it inside setup() without re-parsing the file on every run. The same CSV
// is consumed by both modeler and forecastor (they each take user_files
// ids; the file is generic enough for either workflow).
const ANALYSIS_FIXTURE_NAME = 'forecast_e2e_long.csv';
const ANALYSIS_FIXTURE_BYTES = open(`./fixtures/${ANALYSIS_FIXTURE_NAME}`, 'b');

// AWS ALB occasionally sends HTTP/2 GoAway (k6 error_code=1401) on the
// first request of a connection, especially against cold edges. Retry
// once with backoff before giving up.
function postWithRetry(url, body, params, attempts = 3) {
  let lastRes;
  for (let i = 0; i < attempts; i++) {
    lastRes = http.post(url, body, params);
    const transportFailed = lastRes.status === 0 || lastRes.error_code;
    if (!transportFailed) return lastRes;
    console.warn(
      `[setup] transport failure attempt ${i + 1}/${attempts} ` +
      `status=${lastRes.status} error_code=${lastRes.error_code} error="${lastRes.error}"`,
    );
    sleep(2 * (i + 1));
  }
  return lastRes;
}

// Called from setup(). Creates the minimum state each agent needs so the
// test is self-bootstrapping: one load-test run = one fresh chat per agent
// (and one uploaded fixture file for modeler).

function createChat(path, title, label) {
  const url = `${BASE_URL}${path}`;
  const res = postWithRetry(
    url,
    JSON.stringify({ title }),
    {
      headers: defaultHeaders(),
      timeout: '30s',
      tags: { setup: label },
      // Global options discard bodies to keep memory sane during the test;
      // setup() needs the body to read the created chat_id.
      responseType: 'text',
    },
  );

  // Transport-level failures (DNS, TLS, connection refused, timeout).
  // status === 0 or non-empty error_code means we never got an HTTP response.
  if (res.status === 0 || res.error_code) {
    fail(
      `[setup] ${label} chat request never received a response. ` +
      `url=${url} error_code=${res.error_code} error="${res.error}"`,
    );
  }

  if (res.status < 200 || res.status >= 300) {
    const snippet = res.body ? String(res.body).slice(0, 400) : '(empty body)';
    fail(`[setup] ${label} chat creation failed: url=${url} status=${res.status} body=${snippet}`);
  }

  if (!res.body) {
    fail(`[setup] ${label} chat creation returned status=${res.status} but empty body (url=${url})`);
  }

  let body;
  try {
    body = res.json();
  } catch (e) {
    fail(`[setup] ${label} chat response was not JSON: url=${url} status=${res.status} body=${String(res.body).slice(0, 400)}`);
  }

  const chatId = body && (body.chat_id || body.id);
  if (!chatId) {
    fail(`[setup] ${label} chat response missing chat_id/id: body=${JSON.stringify(body).slice(0, 400)}`);
  }
  return chatId;
}

export function bootstrapQuerierChat() {
  if (QUERIER_CHAT_ID) {
    console.log(`[setup] Reusing QUERIER_CHAT_ID=${QUERIER_CHAT_ID}`);
    return QUERIER_CHAT_ID;
  }
  const chatId = createChat('/api/querier/chats', `k6-loadtest-${Date.now()}`, 'querier');
  console.log(`[setup] Created querier chat=${chatId}`);
  return chatId;
}

export function bootstrapModelerChat() {
  if (MODELER_CHAT_ID) {
    console.log(`[setup] Reusing MODELER_CHAT_ID=${MODELER_CHAT_ID}`);
    return MODELER_CHAT_ID;
  }
  const chatId = createChat('/api/modeler/chats', `k6-loadtest-${Date.now()}`, 'modeler');
  console.log(`[setup] Created modeler chat=${chatId}`);
  return chatId;
}

export function bootstrapForecastorChat() {
  if (FORECASTOR_CHAT_ID) {
    console.log(`[setup] Reusing FORECASTOR_CHAT_ID=${FORECASTOR_CHAT_ID}`);
    return FORECASTOR_CHAT_ID;
  }
  const chatId = createChat('/api/forecastor/chats', `k6-loadtest-${Date.now()}`, 'forecastor');
  console.log(`[setup] Created forecastor chat=${chatId}`);
  return chatId;
}

// Uploads lib/fixtures/forecast_e2e_long.csv to /api/files/upload once per
// run and returns the resulting file id, fanned out to every modeler /
// forecastor VU via setupData. Honors MODELER_FILE_IDS env var as an
// override so engineers can point load tests at a pre-staged file when
// debugging (skips the upload entirely). The env var name is kept for
// backwards compatibility — the file is generic across the two agents.
export function bootstrapAnalysisFile() {
  if (MODELER_FILE_IDS && MODELER_FILE_IDS.length > 0) {
    console.log(`[setup] Reusing MODELER_FILE_IDS=${MODELER_FILE_IDS.join(',')}`);
    return MODELER_FILE_IDS;
  }

  const url = `${BASE_URL}/api/files/upload`;
  // k6's http.file builds a multipart part; we pass it as the body so k6
  // sets Content-Type: multipart/form-data with a boundary. defaultHeaders()
  // would force Content-Type: application/json, breaking the upload, so we
  // build a slimmer header set here.
  const body = {
    file: http.file(ANALYSIS_FIXTURE_BYTES, ANALYSIS_FIXTURE_NAME, 'text/csv'),
  };
  const params = {
    headers: {
      Authorization: `Bearer ${AUTH_TOKEN}`,
      Accept: 'application/json',
      'User-Agent': 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36',
    },
    timeout: '60s',
    tags: { setup: 'analysis_file' },
    responseType: 'text',
  };

  const res = postWithRetry(url, body, params);

  if (res.status === 0 || res.error_code) {
    fail(
      `[setup] analysis file upload never received a response. ` +
      `url=${url} error_code=${res.error_code} error="${res.error}"`,
    );
  }
  if (res.status < 200 || res.status >= 300) {
    const snippet = res.body ? String(res.body).slice(0, 400) : '(empty body)';
    fail(`[setup] analysis file upload failed: url=${url} status=${res.status} body=${snippet}`);
  }

  let payload;
  try {
    payload = res.json();
  } catch (e) {
    fail(`[setup] analysis file upload response was not JSON: status=${res.status} body=${String(res.body).slice(0, 400)}`);
  }
  const fileId = payload && payload.id;
  if (!fileId) {
    fail(`[setup] analysis file upload response missing id: body=${JSON.stringify(payload).slice(0, 400)}`);
  }
  console.log(`[setup] Uploaded analysis fixture file=${fileId} (${ANALYSIS_FIXTURE_NAME})`);
  return [fileId];
}
