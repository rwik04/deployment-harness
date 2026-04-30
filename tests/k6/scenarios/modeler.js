import { postJson, checkOk } from '../lib/http.js';
import { modelerPayload } from '../lib/payloads.js';

// POST /api/modeler/chats/{chat_id}/analyze is the heavy entry-point: it
// resolves signed URLs for every uploaded file, runs the ModelerAgent
// LangGraph workflow (derive metrics → trend analysis → forecasts →
// recommendations), persists results to Supabase, and writes summary rows
// to ClickHouse. This stresses file I/O, downstream LLM throughput, and
// the ClickHouse writer simultaneously.
//
// File ids come from setup() — bootstrapAnalysisFile() either uploads the
// fixture CSV in lib/fixtures/ once per run or honors MODELER_FILE_IDS as
// an override. The same uploaded file is shared with the forecastor scenario
// (both agents read from user_files), so setupData exposes it under the
// generic `analysisFileIds` key.
export default function modelerScenario(setupData) {
  const chatId = setupData && setupData.modelerChatId;
  if (!chatId) {
    throw new Error('modelerChatId missing from setup data');
  }
  const fileIds = setupData && setupData.analysisFileIds;
  if (!fileIds || fileIds.length === 0) {
    throw new Error('analysisFileIds missing from setup data — bootstrap should have run.');
  }
  const res = postJson(
    `/api/modeler/chats/${chatId}/analyze`,
    modelerPayload({ fileIds }),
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
