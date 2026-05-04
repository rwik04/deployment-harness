import { postJsonModels, checkOk } from '../lib/http.js';
import { RERANKER_PATH_PREFIX } from '../config.js';

// Realistic query/document pairs. The reranker (BAAI/bge-reranker-v2-m3 by
// default) takes a single query and a batch of candidate passages and
// returns them ordered by relevance. We mirror the typical RAG retrieval
// shape: 8-16 candidate passages per query, each ~200-400 chars. Larger
// batches scale roughly linearly in latency until the per-pod thread pool
// (default 10) saturates.
const RERANK_QUERIES = [
  'How does inflation affect bond yields?',
  'What are the differences between SaaS and PaaS revenue recognition?',
  'Explain the impact of FX volatility on cross-border payments.',
  'Compare net-interest margin trends between Brazilian fintechs in 2025.',
  'What is the regulatory framework for open banking in the EU?',
  'How do you calculate gross margin for a marketplace business?',
  'What drives unit economics in lending businesses?',
];

const PASSAGES = [
  'Bond yields rise when central banks raise short-term rates to combat inflation, since investors demand higher returns to hold longer-duration debt.',
  'Software-as-a-Service revenue is typically recognized ratably over the subscription term under ASC 606, while platform-as-a-service revenue may include performance-obligation milestones.',
  'Foreign-exchange volatility increases hedging costs and creates timing mismatches between booked revenue and realized cash flows for cross-border merchants.',
  'Brazilian neobanks reported sequential NIM compression in Q3 2025 driven by a higher cost of funding as the Selic rate climbed back above 12%.',
  'PSD2 mandates that banks expose dedicated APIs for account information and payment-initiation services, with strong customer authentication required by default.',
  'Marketplace gross margin equals take-rate revenue minus payment-processing fees, fraud losses, and any subsidy used to incentivize order frequency.',
  'Lending unit economics are sensitive to default-rate cohort behavior, cost of capital, origination costs per dollar deployed, and recovery rates net of collection fees.',
  'A Treasury yield curve inversion has historically preceded recessions by 12 to 18 months, though the lead time has widened in the 2020s.',
  'Stripe and Adyen both consolidate FX risk on their balance sheets, allowing merchants to settle in a single home currency at a published spread.',
  'Inter & Co. disclosed in its Q3 2025 earnings that gross loan book grew 18% YoY, with NIM stable at 8.4% despite a higher mix of secured products.',
  'Open Banking Brazil follows a phased rollout, with Phase 4 (financial services beyond payments and accounts) targeting full coverage by 2026.',
  'A two-sided marketplace recognizes revenue net of supplier payouts under ASC 606, treating itself as an agent rather than a principal.',
];

function pick(list) {
  return list[Math.floor(Math.random() * list.length)];
}

// Build a request body with N candidate documents, deterministic per VU
// iteration but varied across iterations.
function buildPayload({ numDocs = 10 } = {}) {
  const docs = [];
  // Shuffle a copy of PASSAGES so we don't always send the same first N.
  const pool = PASSAGES.slice();
  for (let i = pool.length - 1; i > 0; i--) {
    const j = Math.floor(Math.random() * (i + 1));
    [pool[i], pool[j]] = [pool[j], pool[i]];
  }
  for (let i = 0; i < numDocs && i < pool.length; i++) {
    docs.push({ id: `doc_${i}_${Math.random().toString(36).slice(2, 9)}`, text: pool[i] });
  }
  return {
    query: pick(RERANK_QUERIES),
    documents: docs,
  };
}

// POST /reranker/api/v1/rerank — score a query against N documents and
// return them sorted by similarity. Service runs the model on a thread
// pool (default 10 workers), so steady-state throughput is gated by:
//   threads * (1 / per-request seconds).
// On CPU with 10 docs/req this is typically ~50ms/req (GPU) to ~500ms/req
// (CPU). Reranker uses connection-limit middleware (default 100) — past
// that, requests get 503. We don't retry; a 503 is a real saturation
// signal for capacity planning.
export default function rerankerScenario() {
  const res = postJsonModels(
    `${RERANKER_PATH_PREFIX}/api/v1/rerank`,
    buildPayload({ numDocs: 10 }),
    'reranker',
    { timeout: '60s', tags: { step: 'rerank' } },
  );
  if (!checkOk(res, 'reranker.rerank')) return;

  // Validate the response shape so we catch silent contract regressions
  // (e.g. backend returning {} on a transient model-load failure).
  try {
    const data = res.json();
    const ok = data && Array.isArray(data.data) && data.data.length > 0;
    if (!ok) {
      console.warn(`[reranker.rerank] empty/invalid response: ${String(res.body).slice(0, 200)}`);
    }
  } catch (_) {
    console.warn(`[reranker.rerank] non-JSON response status=${res.status}`);
  }
}

export const thresholds = {
  // Reranker is a fast inference path — p95 < 5s on GPU, comfortably
  // < 10s on CPU for 10-doc batches. Bump if you push numDocs > 32.
  'http_req_duration{agent:reranker}': ['p(95)<5000'],
  'http_req_failed{agent:reranker}': ['rate<0.02'],
  'agent_latency{agent:reranker}': ['p(95)<5000', 'p(99)<10000'],
};
