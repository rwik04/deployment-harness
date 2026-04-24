import { postJson, checkOk } from '../lib/http.js';
import { modelerPayload } from '../lib/payloads.js';
import { MODELER_FILE_IDS } from '../config.js';

// POST /api/modeler/chats/{chat_id}/analyze is the heavy entry-point: it
// resolves signed URLs for every uploaded file, runs the ModelerAgent
// LangGraph workflow (derive metrics → trend analysis → forecasts →
// recommendations), persists results to Supabase, and writes summary rows
// to ClickHouse. This stresses file I/O, downstream LLM throughput, and
// the ClickHouse writer simultaneously.
export default function modelerScenario(setupData) {
  const chatId = setupData && setupData.modelerChatId;
  if (!chatId) {
    throw new Error('modelerChatId missing from setup data');
  }
  if (MODELER_FILE_IDS.length === 0) {
    throw new Error('MODELER_FILE_IDS env is required (comma-separated file IDs).');
  }
  const res = postJson(
    `/api/modeler/chats/${chatId}/analyze`,
    modelerPayload({ fileIds: MODELER_FILE_IDS }),
    'modeler',
    { timeout: '300s' },
  );
  checkOk(res, 'modeler.analyze');
}

export const thresholds = {
  'http_req_duration{agent:modeler}': ['p(95)<120000'],
  'http_req_failed{agent:modeler}': ['rate<0.02'],
  'agent_latency{agent:modeler}': ['p(95)<120000'],
};
