import { postJson, getJson, checkOk, checkSseOk } from '../lib/http.js';
import { dashPayload } from '../lib/payloads.js';

// Dash is a 5-call flow in the UI (see agents_ui/src/dash/App.tsx ::
// handleGenerate + DashSidebarContext.tsx :: refreshDashboards +
// dashboardApi.ts :: loadDashboardSpec). Each VU iteration drives the same
// path a real user triggers when they open the workspace, generate a
// dashboard, and view the result:
//
//   1. GET  /api/dash/dashboards
//      Sidebar load — runs from DashSidebarProvider on mount
//      (refreshDashboards). Cheap Supabase row fetch; included so we
//      measure the read path under load too.
//
//   2. POST /api/dash/dashboards/generate                 (text/event-stream)
//      The heavy entry-point. The gateway creates a generation task,
//      pre-fetches CSV signed URLs (1h TTL), pulls the user's OpenAI key
//      from the Supabase vault, then proxies an SSE from the private Dash
//      service. The Dash service runs the LangGraph dashboard pipeline
//      (data load → analysis → chart recommendations → component
//      synthesis → layout). On `event:result` the gateway persists the
//      dashboard row + CSV links and emits a terminal `dashboard_saved`
//      frame, then a final `end` frame.
//
//      Like querier/flash this is gateway-200-then-error-in-stream
//      territory (the gateway returns 200 the moment it opens the SSE,
//      and writes a `type:error` frame if the downstream service
//      crashes). checkSseOk inspects the body for one of the terminal
//      success markers (`dashboard_saved`, `end`, `result`) and absence
//      of a terminal `error` event so those iterations count as failed
//      instead of false-passing under load.
//
//   3. GET  /api/dash/dashboards
//      Mirrors the post-run refreshDashboards() in App.tsx — the UI
//      re-lists dashboards so the new run shows up in the sidebar.
//
//   4. GET  /api/dash/dashboards/{id}?include_components=true
//      Fired by loadDashboardSpec when the user opens the freshly-
//      generated dashboard. Returns the spec + components joined from
//      Supabase.
//
//   5. GET  /api/dash/dashboards/{id}/csv-urls
//   6. GET  /api/dash/dashboards/{id}/csv-sources
//      The UI fires these in parallel (Promise.all in dashboardApi.ts ::
//      fetchDashboardCsvSources) to refresh signed URLs (1h expiry)
//      whenever a dashboard with csv_sources is opened. We model them
//      sequentially — both are read-path so order doesn't matter for
//      the latency metric.
//
// Per-step tags (`step:list_dashboards | generate | list_dashboards_post |
// get_dashboard | csv_urls | csv_sources`) let Grafana break latency down
// per call.
export default function dashScenario(setupData) {
  const fileIds = setupData && setupData.analysisFileIds;
  if (!fileIds || fileIds.length === 0) {
    throw new Error('analysisFileIds missing from setup data — bootstrap should have run.');
  }

  // -------- 1. sidebar: list dashboards --------
  const listRes = getJson(
    '/api/dash/dashboards',
    'dash',
    { timeout: '30s', tags: { step: 'list_dashboards' } },
  );
  if (!checkOk(listRes, 'dash.list_dashboards')) return;

  // -------- 2. generate dashboard (SSE) --------
  // 5-min timeout matches the Dash service worst-case (data analysis +
  // chart-recommendation LLM + component synthesis + layout).
  const generateRes = postJson(
    '/api/dash/dashboards/generate',
    dashPayload({ fileIds }),
    'dash',
    {
      timeout: '300s',
      headers: { Accept: 'text/event-stream' },
      tags: { step: 'generate' },
    },
  );
  if (!checkOk(generateRes, 'dash.generate')) return;
  // Gateway terminal frames (agents_backend/api/dash_api.py): a
  // `dashboard_saved` frame carrying the server-side dashboard_id, then a
  // closing `end` frame. We accept either as a success marker plus the
  // forwarded `result` event from the Dash service.
  if (!checkSseOk(generateRes, 'dash.generate', 'dash', {
    successMarkers: ['dashboard_saved', 'end', 'result'],
  })) return;

  // -------- 3. post-run: refresh dashboards --------
  const listPostRes = getJson(
    '/api/dash/dashboards',
    'dash',
    { timeout: '30s', tags: { step: 'list_dashboards_post' } },
  );
  if (!checkOk(listPostRes, 'dash.list_dashboards_post')) return;

  // Pull the canonical server-side dashboard_id out of the SSE body.
  // The gateway emits `data: {"type":"dashboard_saved","event_type":
  // "dashboard_saved","dashboard_id":"<uuid>"}` once it persists the row
  // (dash_api.py line 453). The client-side dash_id from the request is
  // *not* the row id — the UI also relies on this frame.
  const dashboardId = extractDashboardId(generateRes.body);
  if (!dashboardId) {
    console.warn(`[dash] no dashboard_id in SSE body — skipping load steps. body excerpt: ${String(generateRes.body || '').slice(0, 300)}`);
    return;
  }

  // -------- 4. open dashboard: load spec + components --------
  const getDashRes = getJson(
    `/api/dash/dashboards/${dashboardId}?include_components=true`,
    'dash',
    { timeout: '30s', tags: { step: 'get_dashboard' } },
  );
  if (!checkOk(getDashRes, 'dash.get_dashboard')) return;

  // -------- 5. csv-urls (signed download URLs, 1h TTL) --------
  const csvUrlsRes = getJson(
    `/api/dash/dashboards/${dashboardId}/csv-urls`,
    'dash',
    { timeout: '30s', tags: { step: 'csv_urls' } },
  );
  checkOk(csvUrlsRes, 'dash.csv_urls');

  // -------- 6. csv-sources (linked CSV records) --------
  const csvSourcesRes = getJson(
    `/api/dash/dashboards/${dashboardId}/csv-sources`,
    'dash',
    { timeout: '30s', tags: { step: 'csv_sources' } },
  );
  checkOk(csvSourcesRes, 'dash.csv_sources');
}

// Pull the server-side dashboard_id out of the gateway's `dashboard_saved`
// SSE frame. The gateway always emits it on success (dash_api.py line 453);
// fall back to any `dashboard_id` field if Python ever serializes the keys
// in a different order or the frame format changes. Bounded character gap
// in the primary regex prevents matching across unrelated frames in long
// SSE bodies.
function extractDashboardId(body) {
  if (!body) return null;
  const text = String(body);
  const saved = text.match(/"(?:type|event_type)"\s*:\s*"dashboard_saved"[\s\S]{0,400}?"dashboard_id"\s*:\s*"([^"]+)"/);
  if (saved) return saved[1];
  const fallback = text.match(/"dashboard_id"\s*:\s*"([^"]+)"/);
  return fallback ? fallback[1] : null;
}

export const thresholds = {
  // End-to-end per-iteration HTTP time (6 calls combined). The generate
  // SSE dominates; everything else is read-path. 5 min covers a worst-
  // case slow run; we only fail if p95 bumps into this ceiling.
  'http_req_duration{agent:dash}': ['p(95)<300000'],
  'http_req_failed{agent:dash}':   ['rate<0.02'],
  // Per-step SLOs so Grafana surfaces regressions in one call vs the
  // others. The generate step inherits the heavy agent SLA; the read-
  // path calls should be sub-second under healthy load.
  'http_req_duration{agent:dash,step:list_dashboards}':      ['p(95)<2000'],
  'http_req_duration{agent:dash,step:generate}':             ['p(95)<240000'],
  'http_req_duration{agent:dash,step:list_dashboards_post}': ['p(95)<2000'],
  'http_req_duration{agent:dash,step:get_dashboard}':        ['p(95)<3000'],
  'http_req_duration{agent:dash,step:csv_urls}':             ['p(95)<3000'],
  'http_req_duration{agent:dash,step:csv_sources}':          ['p(95)<3000'],
  // Custom Trend metric (lib/http.js::agentLatency). Wider p99 window
  // because the SSE step skews the tail.
  'agent_latency{agent:dash}': ['p(95)<240000', 'p(99)<300000'],
  // Stream-level failures (gateway 200 + downstream `event:error`). Caps
  // the false-pass rate that pure status checks would otherwise miss.
  'agent_errors{agent:dash,status:sse_error}': ['count<5'],
};
