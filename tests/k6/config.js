// Centralized config for all load-test scenarios.
// Override via `k6 run -e BASE_URL=... -e AUTH_TOKEN=...`.

import encoding from 'k6/encoding';

const env = (key, fallback) => (__ENV[key] !== undefined && __ENV[key] !== '' ? __ENV[key] : fallback);

export const BASE_URL = env('BASE_URL', 'https://api-aws.finaiance.com').replace(/\/+$/, '');

// Models gateway (DeepSeek OCR + Reranker). Default host is the AWS ALB
// (models-aws); nginx on models.finaiance.com uses a different OCR prefix — see
// OCR_PATH_PREFIX. Auth is a static API key (Bearer), not the Supabase JWT.
export const MODELS_BASE_URL = env('MODELS_BASE_URL', 'https://models-aws.finaiance.com').replace(/\/+$/, '');

// OCR URL prefix after MODELS_BASE_URL. AWS ALB (k8s/models/ingress-alb.yml)
// rewrites ^/ocr/deepseek/ocr/(.*) → /$1 at the pod, so callers must use
// /ocr/deepseek/ocr/v1/ocr. Nginx (models_deployment/nginx/nginx.conf) strips
// /ocr/deepseek/ only — use -e OCR_PATH_PREFIX=/ocr/deepseek for that gateway.
export const OCR_PATH_PREFIX = env('OCR_PATH_PREFIX', '/ocr/deepseek/ocr').replace(/\/+$/, '');
export const RERANKER_PATH_PREFIX = env('RERANKER_PATH_PREFIX', '/reranker').replace(/\/+$/, '');

// API_KEY env on the model services. Empty string disables auth on those
// services; if the deployed service has API_KEY set, this is required.
export const MODELS_API_KEY = env('MODELS_API_KEY', '');

// OCR fixture. Resolution order:
//   1. -e OCR_IMAGE_BASE64=<string>   (already-encoded image; cheapest)
//   2. -e OCR_IMAGE_PATH=<path>        (k6 reads + encodes here at init)
//   3. ./lib/fixtures/ocr-sample.jpg   (auto-detected if present)
//   4. 1x1 PNG fallback                (boots without any fixture)
//
// Resolved at init time in config.js so paths are relative to the project
// root (where main.js lives), not the calling scenario script — k6's
// `open()` is otherwise relative to the file that called it.
const OCR_IMAGE_BASE64_OVERRIDE = env('OCR_IMAGE_BASE64', '');
const OCR_IMAGE_PATH = env('OCR_IMAGE_PATH', '');
// 1x1 transparent PNG — minimal valid payload so the scenario boots without
// a fixture file. Real OCR latency requires a representative image.
const OCR_FALLBACK_IMAGE_B64 =
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAACklEQVR4nGMAAQAABQABDQottAAAAABJRU5ErkJggg==';

function loadOcrImage() {
  if (OCR_IMAGE_BASE64_OVERRIDE) return OCR_IMAGE_BASE64_OVERRIDE;
  // Try the explicit path first, then a default location at the project root.
  const candidates = [];
  if (OCR_IMAGE_PATH) candidates.push(OCR_IMAGE_PATH);
  candidates.push('./lib/fixtures/ocr-sample.jpg');
  for (const p of candidates) {
    try {
      const bin = open(p, 'b');
      console.log(`[ocr] using image fixture: ${p}`);
      return encoding.b64encode(bin);
    } catch (e) {
      if (OCR_IMAGE_PATH && p === OCR_IMAGE_PATH) {
        console.warn(`[ocr] OCR_IMAGE_PATH=${p} unreadable (${e}); trying default fixture`);
      }
    }
  }
  console.warn('[ocr] no fixture image found; using 1x1 PNG fallback (latency will not be representative)');
  return OCR_FALLBACK_IMAGE_B64;
}

export const OCR_IMAGE_B64 = loadOcrImage();

// Supabase JWT. Pass at invocation: `-e AUTH_TOKEN=eyJ...`.
export const AUTH_TOKEN = env('AUTH_TOKEN', '');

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
// `ocr` and `reranker` target the models gateway (MODELS_BASE_URL) and are
// off by default — they need a separate API key and don't share auth with
// the agent scenarios. Enable explicitly: `-e ENABLED_AGENTS=ocr,reranker`.
export const ENABLED_AGENTS = env('ENABLED_AGENTS', 'deepResearch,querier,modeler,flash,forecastor,dash')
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

// Headers for the models gateway (OCR / reranker). MODELS_API_KEY is
// optional: if the deployed service has API_KEY set, requests without
// `Authorization: Bearer …` get a 401/403, so set it via -e MODELS_API_KEY.
export function modelsHeaders() {
  const headers = {
    'Content-Type': 'application/json',
    Accept: 'application/json',
    'User-Agent': 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36',
  };
  if (MODELS_API_KEY) {
    headers.Authorization = `Bearer ${MODELS_API_KEY}`;
  }
  return headers;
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
  default100: {
    querier:      { vus: 30, duration: '5m' },
    // deepResearch: { vus: 60, duration: '5m' },
    flash:        { vus: 15, duration: '5m' },
    modeler:      { vus: 20, duration: '5m' },
    forecastor:   { vus: 20, duration: '5m' },
    dash:         { vus: 15, duration: '5m' },
    ocr:          { vus: 5,  duration: '5m' },
    reranker:     { vus: 10, duration: '5m' },
  },

  default200: {
    querier:      { vus: 60, duration: '5m' },
    // deepResearch: { vus: 60, duration: '5m' },
    flash:        { vus: 30, duration: '5m' },
    modeler:      { vus: 40, duration: '5m' },
    forecastor:   { vus: 40, duration: '5m' },
    dash:         { vus: 30, duration: '5m' },
    ocr:          { vus: 10, duration: '5m' },
    reranker:     { vus: 20, duration: '5m' },
  },

  // Model-only profiles: target OCR + /reranker without
  // touching agents-backend. Use these to benchmark the model gateway
  // in isolation. Pair with `-e ENABLED_AGENTS=ocr,reranker`.
  models_smoke: {
    ocr:      { vus: 1, duration: '2m' },
    reranker: { vus: 2, duration: '2m' },
  },
  models_load: {
    ocr:      { vus: 8,  duration: '5m' },
    reranker: { vus: 24, duration: '5m' },
  },
  models_stress: {
    ocr:      { stages: [{ target: 16, duration: '2m' }, { target: 16, duration: '8m' }] },
    reranker: { stages: [{ target: 64, duration: '2m' }, { target: 64, duration: '8m' }] },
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
    dash:         { stages: [{ target: 4, duration: '2m' }, { target: 4, duration: '15m' }] },
    ocr:          { stages: [{ target: 5, duration: '2m' }, { target: 5, duration: '15m' }] },
    reranker:     { stages: [{ target: 15, duration: '2m' }, { target: 15, duration: '15m' }] },
  },
  // Ramp from 0 up to N concurrent VUs over 3m, then hold at N for 20m.
  ramp50: {
    deepResearch: { stages: [{ target: 15, duration: '3m' }, { target: 15, duration: '20m' }] },
    querier:      { stages: [{ target: 18, duration: '3m' }, { target: 18, duration: '20m' }] },
    modeler:      { stages: [{ target: 8,  duration: '3m' }, { target: 8,  duration: '20m' }] },
    flash:        { stages: [{ target: 9,  duration: '3m' }, { target: 9,  duration: '20m' }] },
    forecastor:   { stages: [{ target: 8,  duration: '3m' }, { target: 8,  duration: '20m' }] },
    dash:         { stages: [{ target: 8,  duration: '3m' }, { target: 8,  duration: '20m' }] },
  },
  ramp100: {
    deepResearch: { stages: [{ target: 15, duration: '3m' }, { target: 15, duration: '20m' }] },
    querier:      { stages: [{ target: 40, duration: '5m' }, { target: 90, duration: '5m' }] },
    modeler:      { stages: [{ target: 8,  duration: '3m' }, { target: 8,  duration: '20m' }] },
    flash:        { stages: [{ target: 10,  duration: '5m' }, { target: 10,  duration: '5m' }] },
    forecastor:   { stages: [{ target: 8,  duration: '3m' }, { target: 8,  duration: '20m' }] },
    dash:         { stages: [{ target: 8,  duration: '3m' }, { target: 8,  duration: '20m' }] },
  },
  // Low-intensity smoke test at target RPS.
  smoke: {
    deepResearch: { rate: 1, duration: '5m', preVUs: 2, maxVUs: 5 },
    querier:      { rate: 2, duration: '5m', preVUs: 2, maxVUs: 10 },
    modeler:      { rate: 1, duration: '5m', preVUs: 1, maxVUs: 3 },
    flash:        { rate: 1, duration: '5m', preVUs: 1, maxVUs: 3 },
    forecastor:   { rate: 1, duration: '5m', preVUs: 1, maxVUs: 3 },
    dash:         { rate: 1, duration: '5m', preVUs: 1, maxVUs: 3 },
    ocr:          { rate: 2,  duration: '5m', preVUs: 1, maxVUs: 4 },
    reranker:     { rate: 10, duration: '5m', preVUs: 2, maxVUs: 10 },
  },
  baseline: {
    deepResearch: { rate: 3, duration: '15m', preVUs: 5, maxVUs: 20 },
    querier:      { rate: 10, duration: '15m', preVUs: 10, maxVUs: 50 },
    modeler:      { rate: 2, duration: '15m', preVUs: 3, maxVUs: 10 },
    flash:        { rate: 2, duration: '15m', preVUs: 3, maxVUs: 10 },
    forecastor:   { rate: 2, duration: '15m', preVUs: 3, maxVUs: 10 },
    dash:         { rate: 2, duration: '15m', preVUs: 3, maxVUs: 10 },
    ocr:          { rate: 6,  duration: '15m', preVUs: 3,  maxVUs: 15 },
    reranker:     { rate: 30, duration: '15m', preVUs: 10, maxVUs: 40 },
  },
  stress: {
    deepResearch: { rate: 10, duration: '20m', preVUs: 20, maxVUs: 80 },
    querier:      { rate: 30, duration: '10m', preVUs: 90, maxVUs: 150 },
    modeler:      { rate: 8, duration: '20m', preVUs: 10, maxVUs: 40 },
    flash:        { rate: 5, duration: '10m', preVUs: 10, maxVUs: 30 },
    forecastor:   { rate: 8, duration: '20m', preVUs: 10, maxVUs: 40 },
    dash:         { rate: 8, duration: '20m', preVUs: 10, maxVUs: 40 },
    ocr:          { rate: 20,  duration: '20m', preVUs: 10, maxVUs: 40 },
    reranker:     { rate: 100, duration: '20m', preVUs: 30, maxVUs: 120 },
  },
};

export function profileFor(agent) {
  const profile = PROFILES[LOAD_PROFILE] || PROFILES.smoke;
  return profile[agent];
}
