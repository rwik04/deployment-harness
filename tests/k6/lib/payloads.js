// Realistic payloads seeded from product usage patterns. Each exporter
// returns a fresh object on every call so k6 VUs can't accidentally share
// mutable state.

const RESEARCH_QUERIES = [
  'Summarize the latest macro risks affecting Brazilian fintech lending in 2026.',
  'What are the top three drivers of SaaS gross margin compression this quarter?',
  'Give me a QA-style answer: how does FX volatility flow through our CAC payback?',
  'Compare Nubank and Inter net-interest-margin trends over the last 4 quarters.',
  'What regulatory changes in the US CFPB could affect BaaS revenue in 2026?',
];

const SQL_QUESTIONS = [
  'Orders by region',
  'Show me the top 10 customers by revenue',
  // 'How many daily active users did we have each week over the last 3 months?',
  // 'Which regions had gross margin below 40% in March?',
  // 'List all transactions above $50,000 from the last 30 days ordered by amount.',
];

const MODELER_QUESTIONS = [
  'Build a 12-month forecast from this dataset and highlight key drivers.',
  'Derive liquidity, profitability, and leverage ratios and flag anomalies.',
  'Produce an executive summary with three scenario forecasts.',
  'Detect seasonality and project next-quarter revenue with confidence bands.',
];

const FORECASTOR_QUESTIONS = [
  'Forecast revenue for the next 12 months and explain the main drivers.',
  'Project quarterly cash flow with 80% and 95% confidence intervals.',
  'Detect anomalies in this series and forecast the next 8 weeks.',
  'Generate a 6-month outlook with seasonality decomposition.',
];

const DASH_QUESTIONS = [
  'Build a sales analytics dashboard with revenue, units, and regional breakdowns.',
  'Create a finance overview dashboard with KPIs, trends, and category mix.',
  'Generate a customer cohort dashboard showing retention and lifetime value.',
  'Make an executive dashboard summarizing top KPIs, growth, and anomalies.',
];

const PRESENTATION_BRIEFS = [
  'A 6-slide board deck covering Q1 results, KPIs, risks, and outlook.',
  'A 5-slide investor update focused on growth, margins, and runway.',
  'A 7-slide product strategy deck for the next two quarters.',
  'A 5-slide technical architecture overview of our multi-agent platform.',
];

function pick(list) {
  return list[Math.floor(Math.random() * list.length)];
}

export function deepResearchPayload({ chatId } = {}) {
  return {
    query: pick(RESEARCH_QUERIES),
    chat_id: chatId || null,
    max_loops: 2,
    // The k6 scenario hits /research/stream (the SSE path the UI uses);
    // the field is preserved on the request model but the streaming
    // endpoint always streams regardless. Set true to match UI semantics.
    stream: true,
    qa_mode: false, // faster path: direct answer instead of a full report
    minimum_effort: true, // caps the loop depth under load
    extra_effort: false,
  };
}

export function querierPayload({ dbName }) {
  return {
    query: pick(SQL_QUESTIONS),
    db_name: dbName,
    csv_file_ids: [],
    // Match the UI: the frontend always hits the SSE path. The non-streaming
    // branch awaits a Supabase write-back that the streaming branch swallows,
    // so stream:false surfaces server bugs the UI never triggers — i.e. we'd
    // be load-testing a path real users never take.
    stream: true,
  };
}

export function modelerPayload({ fileIds }) {
  return {
    query: pick(MODELER_QUESTIONS),
    file_ids: fileIds,
    modeler_config: null,
  };
}

// Mirrors ForecastQueryRequest in forecastor_schemas.py — same shape the UI
// sends from the forecast composer. stream:true matches the UI path; the
// gateway opens an SSE that proxies the Forecastor service's TSFM run +
// LLM analysis events.
export function forecastorPayload({ fileIds }) {
  return {
    query: pick(FORECASTOR_QUESTIONS),
    csv_file_ids: fileIds,
    stream: true,
    llm_provider: null,
    llm_model: null,
    forecast_config: null,
  };
}

// Mirrors GenerateDashboardRequest in dash_api.py (the gateway schema) plus
// the streamingApi.ts wrapper the UI uses (stream:true + client-side
// task_id/dashboard_id — both are ignored by the gateway, which generates
// its own server-side ids, but we send them so the body matches what real
// browsers send byte-for-byte). max_charts:2 = "Quick" mode, the UI's
// default detail level (DashComposer.tsx line 42); raise to 25 to drive
// the heavier "Detailed" path.
export function dashPayload({ fileIds, maxCharts = 2 } = {}) {
  return {
    query: pick(DASH_QUESTIONS),
    csv_file_ids: fileIds,
    min_charts: 2,
    max_charts: maxCharts,
    stream: true,
    task_id: `task_${Date.now()}_${Math.random().toString(36).slice(2, 9)}`,
    dashboard_id: `dash_${Math.random().toString(36).slice(2, 14)}`,
  };
}

// Matches CreatePresentationRequest in flash_schemas.py — the same shape the
// UI sends from UniversalComposer. The old `/presentations/generate` payload
// (template/export_as) is deliberately gone; the UI never hits that endpoint.
export function flashCreatePayload() {
  const content = pick(PRESENTATION_BRIEFS);
  return {
    content,
    n_slides: 5,
    language: 'English',
    title: `k6-flash-${Date.now()}`,
    tone: 'professional',
    verbosity: 'standard',
    instructions: content,
    include_table_of_contents: false,
    include_title_slide: true,
    web_search: false,
  };
}
