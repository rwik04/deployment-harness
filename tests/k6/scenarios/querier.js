import { postJson, checkOk, checkSseOk } from '../lib/http.js';
import { querierPayload } from '../lib/payloads.js';
import { QUERIER_DB_NAME } from '../config.js';

// POST /api/querier/chats/{chat_id}/query is the primary agent entry-point.
// Under the hood it invokes SQLofThought → Toolbox (ClickHouse-first, falls
// back to Postgres) and optionally sandbox CSV execution. We mirror the UI
// exactly: stream:true + Accept: text/event-stream. k6's http.post blocks
// until the stream closes, so res.timings.duration captures the full
// end-to-end latency even though bytes arrive incrementally.
//
// The gateway returns 200 as soon as it opens the SSE; if the downstream
// querier service is down it writes an `event:error` into the stream and
// closes. A status-only check therefore false-passes under load (observed
// at ~40 concurrent users when the service crashed). checkSseOk inspects
// the accumulated body for a terminal `result` event and absence of an
// `error` event so those iterations are recorded as failed.
export default function querierScenario(setupData) {
  const chatId = setupData && setupData.querierChatId;
  if (!chatId) {
    throw new Error('querierChatId missing from setup data');
  }
  const res = postJson(
    `/api/querier/chats/${chatId}/query`,
    querierPayload({ dbName: QUERIER_DB_NAME }),
    'querier',
    {
      timeout: '180s',
      headers: { Accept: 'text/event-stream' },
    },
  );
  if (!checkOk(res, 'querier.query')) return;
  checkSseOk(res, 'querier.query', 'querier');
}

export const thresholds = {
  'http_req_duration{agent:querier}': ['p(95)<15000'],
  'http_req_failed{agent:querier}': ['rate<0.02'],
  'agent_latency{agent:querier}': ['p(95)<15000', 'p(99)<45000'],
  // Stream-level failures (gateway 200 + downstream-error event). Caps the
  // false-pass rate that pure status checks would otherwise miss.
  'agent_errors{agent:querier,status:sse_error}': ['count<5'],
};
