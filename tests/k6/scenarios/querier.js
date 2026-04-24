import { postJson, checkOk } from '../lib/http.js';
import { querierPayload } from '../lib/payloads.js';
import { QUERIER_DB_NAME } from '../config.js';

// POST /api/querier/chats/{chat_id}/query is the primary agent entry-point.
// Under the hood it invokes SQLofThought → Toolbox (ClickHouse-first, falls
// back to Postgres) and optionally sandbox CSV execution. We mirror the UI
// exactly: stream:true + Accept: text/event-stream. k6's http.post blocks
// until the stream closes, so res.timings.duration captures the full
// end-to-end latency even though bytes arrive incrementally.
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
  checkOk(res, 'querier.query');
}

export const thresholds = {
  'http_req_duration{agent:querier}': ['p(95)<15000'],
  'http_req_failed{agent:querier}': ['rate<0.02'],
  'agent_latency{agent:querier}': ['p(95)<15000', 'p(99)<45000'],
};
