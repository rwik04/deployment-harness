import { postJson, checkOk } from '../lib/http.js';
import { deepResearchPayload } from '../lib/payloads.js';

// POST /api/deep-research/research is the non-streaming entry-point for the
// deep-research graph. It covers the full hot path: chat/conversation create
// → provider key lookup → deep-research service call → LangGraph execution →
// DB persist. Exercising this endpoint stresses every downstream dependency
// (Supabase, user_api_keys vault, deep-research-service, LLM provider).
export default function deepResearchScenario() {
  const res = postJson(
    '/api/deep-research/research',
    deepResearchPayload(),
    'deep-research',
    { timeout: '300s' }, // qa_mode+minimum_effort should finish well under this
  );
  checkOk(res, 'deep-research.research');
}

export const thresholds = {
  'http_req_duration{agent:deep-research}': ['p(95)<180000'], // research is slow; 180s p95
  'http_req_failed{agent:deep-research}': ['rate<0.02'],
  'agent_latency{agent:deep-research}': ['p(95)<180000'],
};
