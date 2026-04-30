// Centralized config for all load-test scenarios.
// Override via `k6 run -e BASE_URL=... -e AUTH_TOKEN=...`.

const env = (key, fallback) => (__ENV[key] !== undefined && __ENV[key] !== '' ? __ENV[key] : fallback);

export const BASE_URL = env('BASE_URL', 'https://api-aws.finaiance.com').replace(/\/+$/, '');

// Supabase JWT. Pass at invocation: `-e AUTH_TOKEN=eyJ...`.
export const AUTH_TOKEN = env('AUTH_TOKEN', 'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJzdWIiOiI0MWQ5YWMyYi1mN2E3LTRmNzgtODdjMC1lODVkOGNhMjEyODciLCJhdWQiOiJhdXRoZW50aWNhdGVkIiwiZXhwIjoxNzc3NTc2NjA1LCJpYXQiOjE3Nzc1NzMwMDUsImVtYWlsIjoiZGV2aWNoYW5kQGZpbmFpYW5jZS5jb20iLCJwaG9uZSI6IiIsImFwcF9tZXRhZGF0YSI6eyJwcm92aWRlciI6InNzbzoxY2FiM2FkMi0xMWY0LTQyMTgtOGU2Yi03NGMzZTlhOGI5ZDYiLCJwcm92aWRlcnMiOlsic3NvOjFjYWIzYWQyLTExZjQtNDIxOC04ZTZiLTc0YzNlOWE4YjlkNiJdfSwidXNlcl9tZXRhZGF0YSI6eyJjdXN0b21fY2xhaW1zIjp7ImRlcGFydG1lbnQiOiJGb3VuZGluZyB0ZWFtIiwiZW1wbG95ZWVfaWQiOiJJRDAwMDIiLCJmaXJzdF9uYW1lIjoiRGV2aWNoYW5kIiwibGFzdF9uYW1lIjoiQnVkYWdhbSIsInRpdGxlIjoiQ28tRm91bmRlciBcdTAwMjYgQ1RPIiwidHlwZSI6IndvcmsifSwiZW1haWwiOiJkZXZpY2hhbmRAZmluYWlhbmNlLmNvbSIsImVtYWlsX3ZlcmlmaWVkIjp0cnVlLCJpc3MiOiJodHRwczovL2FjY291bnRzLmdvb2dsZS5jb20vby9zYW1sMj9pZHBpZD1DMDM5NWg4b2EiLCJwaG9uZV92ZXJpZmllZCI6ZmFsc2UsInN1YiI6ImRldmljaGFuZEBmaW5haWFuY2UuY29tIn0sInJvbGUiOiJhdXRoZW50aWNhdGVkIiwiYWFsIjoiYWFsMSIsImFtciI6W3sibWV0aG9kIjoic3NvL3NhbWwiLCJ0aW1lc3RhbXAiOjE3Nzc1NTkwMDYsInByb3ZpZGVyIjoiMWNhYjNhZDItMTFmNC00MjE4LThlNmItNzRjM2U5YThiOWQ2In1dLCJzZXNzaW9uX2lkIjoiMTE0OTZmOGEtMzg0OS00OGJmLWExNmEtNGE0MzBiNWUwM2FmIiwiaXNfYW5vbnltb3VzIjpmYWxzZX0.vhWXG712oEWf6vS9aPogMezGhUbCwl6-LPmykaKux_o');

// Pre-provisioned fixtures. Create these once in the target environment
// (via the UI or a bootstrap script) and export their IDs before running.
export const QUERIER_CHAT_ID = env('QUERIER_CHAT_ID', '');
export const MODELER_CHAT_ID = env('MODELER_CHAT_ID', '');
export const FORECASTOR_CHAT_ID = env('FORECASTOR_CHAT_ID', '');
export const MODELER_FILE_IDS = env('MODELER_FILE_IDS', '')
  .split(',')
  .map((s) => s.trim())
  .filter(Boolean);
export const QUERIER_DB_NAME = env('QUERIER_DB_NAME', 'finai_db_1');

// Which scenarios to execute. Comma-separated list, e.g. `deepResearch,querier`.
export const ENABLED_AGENTS = env('ENABLED_AGENTS', 'deepResearch,querier,modeler,flash,forecastor')
  .split(',')
  .map((s) => s.trim())
  .filter(Boolean);

// Soak vs smoke. Values are minutes.
export const LOAD_PROFILE = env('LOAD_PROFILE', 'users10'); // users10 | users25 | ramp25 | ramp50 | smoke | baseline | stress

export function defaultHeaders() {
  if (!AUTH_TOKEN) {
    throw new Error('AUTH_TOKEN is required. Pass -e AUTH_TOKEN=<supabase-jwt>.');
  }
  return {
    'Content-Type': 'application/json',
    Authorization: `Bearer ${AUTH_TOKEN}`,
    Accept: 'application/json',
    // AWS WAF/ALB occasionally rejects k6's default `k6/v0.x.x` UA with
    // HTTP/2 GoAway. Use a browser-ish UA so we look like any other client.
    'User-Agent': 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36',
  };
}

// Profiles come in three shapes. main.js picks the executor automatically:
//   { vus, duration }                         → constant-vus (concurrent users)
//   { rate, duration, preVUs, maxVUs }        → constant-arrival-rate (target RPS)
//   { stages: [{target, duration}, ...] }     → ramping-vus (ramp + hold)
//
// `users*` profiles simulate a fixed population of concurrent users.
// `ramp*`  profiles ramp concurrency up and then hold at the peak.
// `smoke/baseline/stress` profiles drive a target RPS and only grow VUs
// when latency forces it — so concurrency stays near preVUs unless the
// server slows down. Use `ramp*` instead when you explicitly want to
// drive concurrency regardless of server speed.
//
// The VU split across agents mirrors realistic product usage (querier
// is the most-used agent; modeler/flash are heavier but less frequent).
export const PROFILES = {
  // 10 concurrent simulated users total, weighted across agents.
  default: {
    querier:      { vus: 100, duration: '5m' },
    // deepResearch: { vus: 60, duration: '5m' },
    flash:        { vus: 40, duration: '5m' },
    modeler:      { vus: 20, duration: '5m' },
    forecastor:   { vus: 1, duration: '5m' },
  },
  
  // Ramp from 0 up to N concurrent VUs over 2m, then hold at N for 15m.
  // Use when you want predictable concurrency growth regardless of server
  // response time. `target` is the VU count k6 will linearly interpolate
  // toward within each stage.
  ramp25: {
    deepResearch: { stages: [{ target: 20, duration: '1m' }, { target: 20, duration: '5m' }] },
    querier:      { stages: [{ target: 40, duration: '1m' }, { target: 40, duration: '5m' }] },
    modeler:      { stages: [{ target: 4, duration: '2m' }, { target: 4, duration: '15m' }] },
    flash:        { stages: [{ target: 5, duration: '2m' }, { target: 5, duration: '15m' }] },
    forecastor:   { stages: [{ target: 4, duration: '2m' }, { target: 4, duration: '15m' }] },
  },
  // Ramp from 0 up to N concurrent VUs over 3m, then hold at N for 20m.
  ramp50: {
    deepResearch: { stages: [{ target: 15, duration: '3m' }, { target: 15, duration: '20m' }] },
    querier:      { stages: [{ target: 18, duration: '3m' }, { target: 18, duration: '20m' }] },
    modeler:      { stages: [{ target: 8,  duration: '3m' }, { target: 8,  duration: '20m' }] },
    flash:        { stages: [{ target: 9,  duration: '3m' }, { target: 9,  duration: '20m' }] },
    forecastor:   { stages: [{ target: 8,  duration: '3m' }, { target: 8,  duration: '20m' }] },
  },
  ramp100: {
    deepResearch: { stages: [{ target: 15, duration: '3m' }, { target: 15, duration: '20m' }] },
    querier:      { stages: [{ target: 40, duration: '5m' }, { target: 90, duration: '5m' }] },
    modeler:      { stages: [{ target: 8,  duration: '3m' }, { target: 8,  duration: '20m' }] },
    flash:        { stages: [{ target: 10,  duration: '5m' }, { target: 10,  duration: '5m' }] },
    forecastor:   { stages: [{ target: 8,  duration: '3m' }, { target: 8,  duration: '20m' }] },
  },
  // Low-intensity smoke test at target RPS.
  smoke: {
    deepResearch: { rate: 1, duration: '5m', preVUs: 2, maxVUs: 5 },
    querier:      { rate: 2, duration: '5m', preVUs: 2, maxVUs: 10 },
    modeler:      { rate: 1, duration: '5m', preVUs: 1, maxVUs: 3 },
    flash:        { rate: 1, duration: '5m', preVUs: 1, maxVUs: 3 },
    forecastor:   { rate: 1, duration: '5m', preVUs: 1, maxVUs: 3 },
  },
  baseline: {
    deepResearch: { rate: 3, duration: '15m', preVUs: 5, maxVUs: 20 },
    querier:      { rate: 10, duration: '15m', preVUs: 10, maxVUs: 50 },
    modeler:      { rate: 2, duration: '15m', preVUs: 3, maxVUs: 10 },
    flash:        { rate: 2, duration: '15m', preVUs: 3, maxVUs: 10 },
    forecastor:   { rate: 2, duration: '15m', preVUs: 3, maxVUs: 10 },
  },
  stress: {
    deepResearch: { rate: 10, duration: '20m', preVUs: 20, maxVUs: 80 },
    querier:      { rate: 30, duration: '10m', preVUs: 90, maxVUs: 150 },
    modeler:      { rate: 8, duration: '20m', preVUs: 10, maxVUs: 40 },
    flash:        { rate: 5, duration: '10m', preVUs: 10, maxVUs: 30 },
    forecastor:   { rate: 8, duration: '20m', preVUs: 10, maxVUs: 40 },
  },
};

export function profileFor(agent) {
  const profile = PROFILES[LOAD_PROFILE] || PROFILES.smoke;
  return profile[agent];
}
