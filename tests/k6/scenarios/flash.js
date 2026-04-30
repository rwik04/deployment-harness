import { fail } from 'k6';
import { postJson, getJson, checkOk, checkSseOk, parseSseComplete } from '../lib/http.js';
import { flashCreatePayload } from '../lib/payloads.js';

// Layout fixture mirrors what the workspace UI builds at runtime by parsing
// presentation-templates/general/*.tsx (zod → JSON Schema). The Flash service
// at /api/v1/ppt/presentation/prepare validates this against
// PresentationLayoutModel and feeds each slide's `json_schema` to the LLM as
// a structured-output response_format. Matches the simplest 4 layouts from
// the `general` template family.
const FLASH_LAYOUT = JSON.parse(open('../lib/fixtures/flash-layout.json'));

// Flash is a 4-call flow in the UI. Each VU iteration drives the same path
// a real user triggers when they generate a deck end-to-end:
//
//   1. POST /api/flash/presentations/create
//      Persists the presentation row and returns its id.
//
//   2. GET  /api/flash/outlines/stream/{id}    (text/event-stream)
//      Streams LLM-generated outline chunks. Gateway intercepts the
//      terminal `type:complete` event and persists outlines. We extract
//      them from the body for step 3.
//
//   3. POST /api/flash/presentations/{id}/prepare
//      Sends {outlines, layout} so the gateway can persist them and ask
//      Flash to assign a layout per slide. This is the step that decides
//      *which* layout each slide will use — without it /presentations/stream
//      will not know what to render.
//
//   4. GET  /api/flash/presentations/stream/{id}   (text/event-stream)
//      Streams slide generation. Gateway intercepts the terminal
//      `type:complete` event and writes slides+assets to the DB. This is
//      the heaviest step (LLM call per slide) and dominates iteration
//      cost.
//
// Per-step tags (`step:create | outlines_stream | prepare | presentation_stream`)
// let Grafana break latency down per call.
export default function flashScenario() {
  // -------- 1. create presentation record --------
  const createRes = postJson(
    '/api/flash/presentations/create',
    flashCreatePayload(),
    'flash',
    { timeout: '30s', tags: { step: 'create' } },
  );
  if (!checkOk(createRes, 'flash.create')) return;

  let presentation;
  try {
    presentation = createRes.json();
  } catch (_) {
    fail(`[flash] create returned non-JSON: ${String(createRes.body).slice(0, 200)}`);
  }
  const presentationId = presentation && (presentation.id || presentation.presentation_id);
  if (!presentationId) {
    fail(`[flash] create missing id: ${JSON.stringify(presentation).slice(0, 200)}`);
  }

  // -------- 2. stream outlines (SSE) --------
  // k6's http.get blocks until the server closes the stream, so
  // res.timings.duration captures the full generation cost.
  const outlinesRes = getJson(
    `/api/flash/outlines/stream/${presentationId}`,
    'flash',
    {
      timeout: '300s',
      headers: { Accept: 'text/event-stream' },
      tags: { step: 'outlines_stream' },
    },
  );
  if (!checkOk(outlinesRes, 'flash.outlines_stream')) return;
  if (!checkSseOk(outlinesRes, 'flash.outlines_stream', 'flash')) return;

  const outlinesPresentation = parseSseComplete(outlinesRes.body);
  const outlines = outlinesPresentation
    && outlinesPresentation.outlines
    && Array.isArray(outlinesPresentation.outlines.slides)
    ? outlinesPresentation.outlines.slides
    : null;
  if (!outlines || outlines.length === 0) {
    console.warn(`[flash.outlines_stream] no outlines in complete event for ${presentationId}`);
    return;
  }

  // -------- 3. prepare (layout assignment) --------
  // The gateway merges body outlines/layout into the presentation row before
  // proxying to /api/v1/ppt/presentation/prepare on the Flash service.
  const prepareRes = postJson(
    `/api/flash/presentations/${presentationId}/prepare`,
    { outlines, layout: FLASH_LAYOUT },
    'flash',
    { timeout: '120s', tags: { step: 'prepare' } },
  );
  if (!checkOk(prepareRes, 'flash.prepare')) return;

  // -------- 4. stream presentation (SSE) --------
  // This is where slides are actually generated and persisted. The gateway
  // intercepts the `complete` event to bulk_create_slides + bulk_create_assets.
  const slidesRes = getJson(
    `/api/flash/presentations/stream/${presentationId}`,
    'flash',
    {
      timeout: '480s',
      headers: { Accept: 'text/event-stream' },
      tags: { step: 'presentation_stream' },
    },
  );
  if (!checkOk(slidesRes, 'flash.presentation_stream')) return;
  checkSseOk(slidesRes, 'flash.presentation_stream', 'flash');
}

export const thresholds = {
  // End-to-end per-iteration HTTP time (4 calls combined). 8 minutes covers
  // a worst-case slow run; we only fail if median bumps into this ceiling.
  'http_req_duration{agent:flash}': ['p(95)<480000'],
  'http_req_failed{agent:flash}': ['rate<0.02'],
  // Per-step SLOs so Grafana surfaces regressions in one call vs the others.
  'http_req_duration{agent:flash,step:create}':              ['p(95)<3000'],
  'http_req_duration{agent:flash,step:outlines_stream}':     ['p(95)<240000'],
  'http_req_duration{agent:flash,step:prepare}':             ['p(95)<60000'],
  'http_req_duration{agent:flash,step:presentation_stream}': ['p(95)<360000'],
  'agent_latency{agent:flash}': ['p(95)<480000'],
  // Stream-level failures (gateway 200 + downstream-error event).
  'agent_errors{agent:flash,status:sse_error}': ['count<5'],
};
