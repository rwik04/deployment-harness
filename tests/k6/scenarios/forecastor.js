import { fail } from 'k6';
import { postJson, getJson, checkOk, checkSseOk } from '../lib/http.js';
import { forecastorPayload } from '../lib/payloads.js';

// Forecastor is a 5-call flow in the UI (see agents_ui/src/forecastor/
// context/ForecasterContext.tsx). Each VU iteration drives the same path
// a real user triggers when they open the workspace, run a forecast, and
// view the result:
//
//   1. GET  /api/forecastor/chats?limit=50&offset=0
//      Sidebar load — runs from the ForecasterProvider mount effect
//      (refreshChats). Cheap Supabase row fetch; included so we measure
//      the read path under load too.
//
//   2. GET  /api/forecastor/chats/{chat_id}/conversations?limit=50&offset=0
//      Fired when the user opens an existing chat (selectChat). Returns
//      the conversation list the UI renders in the sidebar.
//
//   3. POST /api/forecastor/chats/{chat_id}/forecast       (text/event-stream)
//      The heavy entry-point. The gateway resolves csv_file_ids to signed
//      URLs (6h TTL), persists a forecastor_conversations row, then opens
//      an SSE proxying the private Forecastor-Agent service. The agent
//      runs a TSFM model fit + LLM analysis and emits an `event:result`
//      terminal frame; the gateway writes results to ClickHouse + Supabase
//      as the stream closes.
//
//      Like querier/flash this is gateway-200-then-error-in-stream
//      territory (the gateway returns 200 the moment it opens the SSE,
//      and writes an `event:error` if the downstream agent crashes).
//      checkSseOk inspects the body for the terminal `result` event and
//      the absence of an `error` event so those iterations count as
//      failed instead of false-passing under load.
//
//   4. GET  /api/forecastor/chats/{chat_id}/conversations?limit=50&offset=0
//      Mirrors the post-run refresh in runForecastWithFileIds — the UI
//      re-lists conversations so the new run shows up in the sidebar.
//      We also use the response to grab the freshly-created
//      conversation_id for step 6 (the agent's SSE result frame doesn't
//      include it; the UI relies on the same list call).
//
//   5. GET  /api/forecastor/chats?limit=50&offset=0
//      Mirrors the second refresh in runForecastWithFileIds (refreshChats)
//      — covers the case where the chat row is reordered/updated after
//      a successful conversation.
//
//   6. GET  /api/forecastor/conversations/{conversation_id}
//      Mirrors loadConversationResult — the call the UI fires when the
//      user clicks a saved conversation to view its analysis,
//      recommendations, and chart data. Drives the read path against the
//      forecastor_conversations row + ClickHouse-backed result columns.
//
// Per-step tags (`step:list_chats | list_conversations_pre | forecast |
// list_conversations_post | list_chats_post | get_conversation`) let
// Grafana break latency down per call.
export default function forecastorScenario(setupData) {
  const chatId = setupData && setupData.forecastorChatId;
  if (!chatId) {
    throw new Error('forecastorChatId missing from setup data');
  }
  const fileIds = setupData && setupData.analysisFileIds;
  if (!fileIds || fileIds.length === 0) {
    throw new Error('analysisFileIds missing from setup data — bootstrap should have run.');
  }

  // -------- 1. sidebar: list chats --------
  const listChatsRes = getJson(
    '/api/forecastor/chats?limit=50&offset=0',
    'forecastor',
    { timeout: '30s', tags: { step: 'list_chats' } },
  );
  if (!checkOk(listChatsRes, 'forecastor.list_chats')) return;

  // -------- 2. open chat: list conversations --------
  const listConvsPreRes = getJson(
    `/api/forecastor/chats/${chatId}/conversations?limit=50&offset=0`,
    'forecastor',
    { timeout: '30s', tags: { step: 'list_conversations_pre' } },
  );
  if (!checkOk(listConvsPreRes, 'forecastor.list_conversations_pre')) return;

  // -------- 3. run forecast (SSE) --------
  // 5-min timeout matches the agent's worst-case TSFM fit + LLM narration.
  const forecastRes = postJson(
    `/api/forecastor/chats/${chatId}/forecast`,
    forecastorPayload({ fileIds }),
    'forecastor',
    {
      timeout: '300s',
      headers: { Accept: 'text/event-stream' },
      tags: { step: 'forecast' },
    },
  );
  if (!checkOk(forecastRes, 'forecastor.forecast')) return;
  if (!checkSseOk(forecastRes, 'forecastor.forecast', 'forecastor')) return;

  // -------- 4. post-run: refresh conversations --------
  const listConvsPostRes = getJson(
    `/api/forecastor/chats/${chatId}/conversations?limit=50&offset=0`,
    'forecastor',
    { timeout: '30s', tags: { step: 'list_conversations_post' } },
  );
  if (!checkOk(listConvsPostRes, 'forecastor.list_conversations_post')) return;

  // -------- 5. post-run: refresh chats --------
  // refreshChats() in the context — non-blocking in the UI, so a soft
  // check is enough (no early return on failure; we still want step 6
  // to run if the chats endpoint hiccups).
  const listChatsPostRes = getJson(
    '/api/forecastor/chats?limit=50&offset=0',
    'forecastor',
    { timeout: '30s', tags: { step: 'list_chats_post' } },
  );
  checkOk(listChatsPostRes, 'forecastor.list_chats_post');

  // -------- 6. open result: fetch conversation --------
  // The gateway's SSE doesn't echo conversation_id (the agent's result
  // payload doesn't include it; see Forecastor-Agent/forecastor_agent/
  // app/agent.py::_extract_result), so the UI — and we — fish it out
  // of the freshly-refreshed conversations list. Newest-first ordering
  // is enforced by the repository (created_at desc).
  let convList;
  try {
    convList = listConvsPostRes.json();
  } catch (_) {
    fail(`[forecastor] list_conversations_post returned non-JSON: ${String(listConvsPostRes.body).slice(0, 200)}`);
  }
  const conversations = (convList && convList.conversations) || [];
  if (conversations.length === 0) {
    console.warn(`[forecastor] no conversations after run for chat ${chatId}`);
    return;
  }
  const conversationId = conversations[0] && conversations[0].conversation_id;
  if (!conversationId) {
    console.warn(`[forecastor] latest conversation missing conversation_id: ${JSON.stringify(conversations[0]).slice(0, 200)}`);
    return;
  }

  const getConvRes = getJson(
    `/api/forecastor/conversations/${conversationId}`,
    'forecastor',
    { timeout: '30s', tags: { step: 'get_conversation' } },
  );
  checkOk(getConvRes, 'forecastor.get_conversation');
}

export const thresholds = {
  // End-to-end per-iteration HTTP time (6 calls combined). The forecast
  // SSE dominates; everything else is read-path. 5 min covers a worst-
  // case slow run; we only fail if p95 bumps into this ceiling.
  'http_req_duration{agent:forecastor}': ['p(95)<300000'],
  'http_req_failed{agent:forecastor}':   ['rate<0.02'],
  // Per-step SLOs so Grafana surfaces regressions in one call vs the
  // others. The forecast step inherits the heavy agent SLA; the read-
  // path calls should be sub-second under healthy load.
  'http_req_duration{agent:forecastor,step:list_chats}':              ['p(95)<2000'],
  'http_req_duration{agent:forecastor,step:list_conversations_pre}':  ['p(95)<2000'],
  'http_req_duration{agent:forecastor,step:forecast}':                ['p(95)<240000'],
  'http_req_duration{agent:forecastor,step:list_conversations_post}': ['p(95)<2000'],
  'http_req_duration{agent:forecastor,step:list_chats_post}':         ['p(95)<2000'],
  'http_req_duration{agent:forecastor,step:get_conversation}':        ['p(95)<3000'],
  // Custom Trend metric (lib/http.js::agentLatency). Uses a wider p99
  // window because the SSE step skews the tail.
  'agent_latency{agent:forecastor}': ['p(95)<240000', 'p(99)<300000'],
  // Stream-level failures (gateway 200 + downstream `event:error`).
  // Caps the false-pass rate that pure status checks would otherwise miss.
  'agent_errors{agent:forecastor,status:sse_error}': ['count<5'],
};
