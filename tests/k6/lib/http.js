import http from 'k6/http';
import { check, fail } from 'k6';
import { Trend, Counter } from 'k6/metrics';
import { defaultHeaders, BASE_URL } from '../config.js';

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
