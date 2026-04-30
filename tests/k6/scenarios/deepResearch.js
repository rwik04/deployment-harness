import { postJson, checkOk, checkSseOk } from '../lib/http.js';
import { deepResearchPayload } from '../lib/payloads.js';

// POST /api/deep-research/research/stream is the SSE entry-point the UI
// actually uses (workspace and agents_ui both call /research/stream with
// Accept: text/event-stream). The non-streaming /research endpoint exists
// but bubbles upstream errors as 500, while the streaming endpoint mirrors
// querier/flash: returns 200 and writes a `type:error` event into the
// stream when the upstream fails. Status-only checks would false-pass
// under load — checkSseOk catches it.
//
// Terminal success event from agents_backend/api/deep_research_api.py:923 is
// `data: {"type":"end","event_type":"end","status":"completed"}`.
export default function deepResearchScenario() {
  const res = postJson(
    '/api/deep-research/research/stream',
    deepResearchPayload(),
    'deep-research',
    {
      timeout: '300s',
      headers: { Accept: 'text/event-stream' },
    },
  );
  if (!checkOk(res, 'deep-research.research_stream')) return;
  checkSseOk(res, 'deep-research.research_stream', 'deep-research', {
    successMarkers: ['end'],
  });
}

export const thresholds = {
  'http_req_duration{agent:deep-research}': ['p(95)<180000'], // research is slow; 180s p95
  'http_req_failed{agent:deep-research}': ['rate<0.02'],
  'agent_latency{agent:deep-research}': ['p(95)<180000'],
  // Stream-level failures (gateway 200 + downstream-error event).
  'agent_errors{agent:deep-research,status:sse_error}': ['count<5'],
};
