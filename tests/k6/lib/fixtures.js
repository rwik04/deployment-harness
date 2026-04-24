import http from 'k6/http';
import { fail, sleep } from 'k6';
import { BASE_URL, defaultHeaders, QUERIER_CHAT_ID, MODELER_CHAT_ID } from '../config.js';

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
// test is self-bootstrapping: one load-test run = one fresh chat per agent.
// File uploads for modeler still come from env because they require binary
// upload + bucket configuration that belongs outside the load-test scope.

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
