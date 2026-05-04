import http from 'k6/http';
import { check, fail } from 'k6';
import { Trend, Counter } from 'k6/metrics';
import { defaultHeaders, BASE_URL, modelsHeaders, MODELS_BASE_URL } from '../config.js';

// Per-agent latency + error metrics. Tags let Grafana slice by agent.
export const agentLatency = new Trend('agent_latency', true);
export const agentErrors = new Counter('agent_errors');

// Spreading extraParams over { headers: defaultHeaders() } would wipe the
// defaults (Authorization, UA) if a caller passes its own headers. Merge.
function mergeParams(agentTag, path, defaultTimeout, extraParams) {
  const { headers: extraHeaders, tags: extraTags, ...rest } = extraParams;
  return {
    timeout: defaultTimeout,
    ...rest,
    headers: { ...defaultHeaders(), ...(extraHeaders || {}) },
    tags: { agent: agentTag, endpoint: path, ...(extraTags || {}) },
  };
}

export function postJson(path, body, agentTag, extraParams = {}) {
  const url = `${BASE_URL}${path}`;
  const params = mergeParams(agentTag, path, '240s', extraParams);
  const res = http.post(url, JSON.stringify(body), params);
  agentLatency.add(res.timings.duration, { agent: agentTag });
  if (res.status >= 400 || res.error) {
    agentErrors.add(1, { agent: agentTag, status: String(res.status) });
  }
  return res;
}

// Variant for the models gateway (OCR / reranker). Uses MODELS_BASE_URL
// and a different auth scheme (static API key, not Supabase JWT) so we
// don't pollute the agents helpers with conditional headers.
export function postJsonModels(path, body, agentTag, extraParams = {}) {
  const url = `${MODELS_BASE_URL}${path}`;
  const { headers: extraHeaders, tags: extraTags, ...rest } = extraParams;
  const params = {
    timeout: '300s',
    ...rest,
    headers: { ...modelsHeaders(), ...(extraHeaders || {}) },
    tags: { agent: agentTag, endpoint: path, ...(extraTags || {}) },
  };
  const res = http.post(url, JSON.stringify(body), params);
  agentLatency.add(res.timings.duration, { agent: agentTag });
  if (res.status >= 400 || res.error) {
    agentErrors.add(1, { agent: agentTag, status: String(res.status) });
  }
  return res;
}

export function getJson(path, agentTag, extraParams = {}) {
  const url = `${BASE_URL}${path}`;
  const params = mergeParams(agentTag, path, '60s', extraParams);
  const res = http.get(url, params);
  agentLatency.add(res.timings.duration, { agent: agentTag });
  if (res.status >= 400 || res.error) {
    agentErrors.add(1, { agent: agentTag, status: String(res.status) });
  }
  return res;
}

export function patchJson(path, body, agentTag, extraParams = {}) {
  const url = `${BASE_URL}${path}`;
  const params = mergeParams(agentTag, path, '240s', extraParams);
  const res = http.patch(url, JSON.stringify(body), params);
  agentLatency.add(res.timings.duration, { agent: agentTag });
  if (res.status >= 400 || res.error) {
    agentErrors.add(1, { agent: agentTag, status: String(res.status) });
  }
  return res;
}

export function checkOk(res, name) {
  const ok = check(res, {
    [`${name}: 2xx`]: (r) => r.status >= 200 && r.status < 300,
  });
  if (!ok) {
    // Log once per failure with a bounded excerpt. Full bodies blow up the
    // k6 output when the gateway returns 5xx HTML.
    const body = res.body ? String(res.body).slice(0, 400) : '(empty)';
    console.warn(`[${name}] status=${res.status} body=${body}`);
  }
  return ok;
}

export function requireOk(res, name) {
  if (!checkOk(res, name)) {
    fail(`${name} failed with status ${res.status}`);
  }
}

// SSE bodies from our gateways can come back 200 even when the downstream
// agent crashed mid-stream — the gateway writes its own error event into the
// stream and the HTTP layer never sees a non-2xx. checkSseOk inspects the
// accumulated body for a successful terminal event and the absence of a
// terminal "error" event. Returns true on success; on failure it records a
// custom check failure (so it shows in summary + counts against thresholds)
// and bumps agent_errors so Grafana lights up.
//
// Each agent emits a slightly different terminal vocabulary:
//   - flash:         {"type":"complete"} | {"type":"closing"}
//   - querier:       {"event":"result"}
//   - deep-research: {"type":"end","status":"completed"}
//
// Pass `successMarkers` to override the default ("result"|"complete"|
// "closing"). Any substring match counts.
export function checkSseOk(res, name, agentTag, opts = {}) {
  const body = res.body ? String(res.body) : '';
  const successMarkers = opts.successMarkers || ['result', 'complete', 'closing'];

  const hasError = body.includes('"event":"error"')
    || body.includes('"event": "error"')
    || body.includes('"type":"error"')
    || body.includes('"type": "error"');

  const hasSuccess = successMarkers.some((m) =>
    body.includes(`"event":"${m}"`)
    || body.includes(`"event": "${m}"`)
    || body.includes(`"type":"${m}"`)
    || body.includes(`"type": "${m}"`)
  );

  const ok = !hasError && hasSuccess;
  check(res, { [`${name}: sse-success`]: () => ok });
  if (!ok) {
    agentErrors.add(1, { agent: agentTag, status: 'sse_error' });
    const excerpt = body.slice(0, 600).replace(/\s+/g, ' ');
    console.warn(`[${name}] sse failure (hasError=${hasError} hasSuccess=${hasSuccess}) status=${res.status} body=${excerpt}`);
  }
  return ok;
}

// Pull the final `presentation` object out of an outlines/stream SSE body.
// Flash frames look like:
//   event: response
//   data: {"type":"complete","presentation":{...}}
//
// Returns the parsed presentation, or null if no complete event was found.
export function parseSseComplete(body) {
  if (!body) return null;
  const frames = String(body).split('\n\n');
  // Walk backwards: the complete frame is always near the end.
  for (let i = frames.length - 1; i >= 0; i--) {
    const frame = frames[i];
    if (!frame) continue;
    // Frames may have multiple lines (event:, data:, id:, retry:). Find the
    // data line — there is at most one per frame in our streams.
    const lines = frame.split('\n');
    const dataLine = lines.find((l) => l.startsWith('data: '));
    if (!dataLine) continue;
    const payload = dataLine.slice('data: '.length).trim();
    if (!payload || payload === '[DONE]') continue;
    try {
      const data = JSON.parse(payload);
      if (data && (data.type === 'complete' || data.type === 'closing')) {
        return data.presentation || data;
      }
    } catch (_) {
      // Partial chunk — skip.
    }
  }
  return null;
}
