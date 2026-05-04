// Orchestrator entry. Run with:
//   k6 run -e AUTH_TOKEN=<jwt> -e MODELER_FILE_IDS=id1,id2 \
//          -e LOAD_PROFILE=users10 main.js
//
// Chat IDs for querier/modeler are created automatically in setup(). Pass
// QUERIER_CHAT_ID / MODELER_CHAT_ID if you want to reuse existing chats.
//
// Enable a subset of agents with `-e ENABLED_AGENTS=deepResearch,querier`.
// Send metrics to InfluxDB with:
//   k6 run --out influxdb=http://localhost:8086/k6 main.js

import { ENABLED_AGENTS, profileFor } from './config.js';
import {
  bootstrapQuerierChat,
  bootstrapModelerChat,
  bootstrapForecastorChat,
  bootstrapAnalysisFile,
} from './lib/fixtures.js';
import deepResearchScenario, { thresholds as deepResearchThresholds } from './scenarios/deepResearch.js';
import querierScenario, { thresholds as querierThresholds } from './scenarios/querier.js';
import modelerScenario, { thresholds as modelerThresholds } from './scenarios/modeler.js';
import flashScenario, { thresholds as flashThresholds } from './scenarios/flash.js';
import forecastorScenario, { thresholds as forecastorThresholds } from './scenarios/forecastor.js';
import dashScenario, { thresholds as dashThresholds } from './scenarios/dash.js';
import ocrScenario, { thresholds as ocrThresholds } from './scenarios/ocr.js';
import rerankerScenario, { thresholds as rerankerThresholds } from './scenarios/reranker.js';

const AGENT_REGISTRY = {
  deepResearch: { fn: 'runDeepResearch', exec: 'runDeepResearch', thresholds: deepResearchThresholds, scenarioKey: 'deepResearch' },
  querier:      { fn: 'runQuerier',      exec: 'runQuerier',      thresholds: querierThresholds,      scenarioKey: 'querier' },
  modeler:      { fn: 'runModeler',      exec: 'runModeler',      thresholds: modelerThresholds,      scenarioKey: 'modeler' },
  flash:        { fn: 'runFlash',        exec: 'runFlash',        thresholds: flashThresholds,        scenarioKey: 'flash' },
  forecastor:   { fn: 'runForecastor',   exec: 'runForecastor',   thresholds: forecastorThresholds,   scenarioKey: 'forecastor' },
  dash:         { fn: 'runDash',         exec: 'runDash',         thresholds: dashThresholds,         scenarioKey: 'dash' },
  ocr:          { fn: 'runOcr',          exec: 'runOcr',          thresholds: ocrThresholds,          scenarioKey: 'ocr' },
  reranker:     { fn: 'runReranker',     exec: 'runReranker',     thresholds: rerankerThresholds,     scenarioKey: 'reranker' },
};

function buildScenarios() {
  const scenarios = {};
  const skipped = [];
  for (const agent of ENABLED_AGENTS) {
    const entry = AGENT_REGISTRY[agent];
    if (!entry) {
      throw new Error(`Unknown agent in ENABLED_AGENTS: ${agent}`);
    }
    const profile = profileFor(entry.scenarioKey);
    if (!profile) {
      skipped.push(agent);
      continue;
    }

    if (profile.stages) {
      // ramping-vus: k6 interpolates toward each stage's `target` VU count.
      // Two-stage profiles ([{target:N, duration:rampUp}, {target:N, duration:hold}])
      // give you "ramp from 0 to N, then hold at N". Unlike constant-arrival-rate,
      // concurrency is driven by the stages regardless of server speed.
      // (ramping-vus allocates VUs automatically up to the max stage target —
      // preAllocatedVUs is only a field on arrival-rate executors.)
      scenarios[agent] = {
        executor: 'ramping-vus',
        exec: entry.exec,
        startVUs: profile.startVUs || 0,
        stages: profile.stages,
        tags: { agent },
        gracefulStop: '60s',
        gracefulRampDown: '30s',
      };
    } else if (profile.vus !== undefined) {
      // constant-vus: N simulated users running back-to-back. Right choice
      // when the question is "can the stack handle N concurrent active users?".
      scenarios[agent] = {
        executor: 'constant-vus',
        exec: entry.exec,
        vus: profile.vus,
        duration: profile.duration,
        tags: { agent },
        gracefulStop: '60s',
      };
    } else {
      // constant-arrival-rate: target RPS regardless of per-request latency.
      // VU count scales automatically up to maxVUs when latency grows.
      scenarios[agent] = {
        executor: 'constant-arrival-rate',
        exec: entry.exec,
        rate: profile.rate,
        timeUnit: '1m',
        duration: profile.duration,
        preAllocatedVUs: profile.preVUs,
        maxVUs: profile.maxVUs,
        tags: { agent },
        gracefulStop: '60s',
      };
    }
  }
  if (Object.keys(scenarios).length === 0) {
    const profileName = __ENV.LOAD_PROFILE || 'users10';
    const skippedNote = skipped.length
      ? ` (no profile entry for: ${skipped.join(', ')})`
      : '';
    throw new Error(
      `No scenarios match LOAD_PROFILE=${profileName} ∩ ENABLED_AGENTS=${ENABLED_AGENTS.join(',')}${skippedNote}. ` +
      `Either add agent entries to PROFILES["${profileName}"] in config.js, or pass ` +
      `-e ENABLED_AGENTS=<comma-list> matching that profile ` +
      `(e.g. 'ocr,reranker' for models_smoke/models_load/models_stress).`
    );
  }
  return scenarios;
}

function buildThresholds() {
  const merged = {
    // Global safety net. Keeps us from shipping a "passing" run when
    // error rate is catastrophic even if per-agent thresholds are lax.
    http_req_failed: ['rate<0.05'],
    checks: ['rate>0.95'],
  };
  for (const agent of ENABLED_AGENTS) {
    const entry = AGENT_REGISTRY[agent];
    if (!entry) continue;
    Object.assign(merged, entry.thresholds);
  }
  return merged;
}

export const options = {
  scenarios: buildScenarios(),
  thresholds: buildThresholds(),
  summaryTrendStats: ['avg', 'min', 'med', 'p(90)', 'p(95)', 'p(99)', 'max'],
  // Keep response bodies. With low VU counts (<=50) and agent responses
  // generally <1 MB, memory isn't a concern, and bodies are essential for
  // debugging 4xx/5xx. Flip to true only for sustained high-VU runs.
  discardResponseBodies: false,
  // Cloud-friendly: tag every metric so Grafana Cloud / k6 Cloud slices cleanly.
  tags: { testid: __ENV.TESTID || 'finaiance-agents-loadtest' },
};

export function runDeepResearch(data) { deepResearchScenario(data); }
export function runQuerier(data)      { querierScenario(data); }
export function runModeler(data)      { modelerScenario(data); }
export function runFlash(data)        { flashScenario(data); }
export function runForecastor(data)   { forecastorScenario(data); }
export function runDash(data)         { dashScenario(data); }
export function runOcr(data)          { ocrScenario(data); }
export function runReranker(data)     { rerankerScenario(data); }

export function setup() {
  console.log(`[setup] Load profile=${__ENV.LOAD_PROFILE || 'users10'}, agents=${ENABLED_AGENTS.join(',')}`);
  const data = { startedAt: new Date().toISOString() };
  if (ENABLED_AGENTS.includes('querier')) {
    data.querierChatId = bootstrapQuerierChat();
  }
  if (ENABLED_AGENTS.includes('modeler')) {
    data.modelerChatId = bootstrapModelerChat();
  }
  if (ENABLED_AGENTS.includes('forecastor')) {
    data.forecastorChatId = bootstrapForecastorChat();
  }
  // Modeler, forecastor, and dash all consume CSV file ids from
  // /api/files/upload. Upload the fixture once (or honor MODELER_FILE_IDS)
  // and fan out to all three.
  if (
    ENABLED_AGENTS.includes('modeler')
    || ENABLED_AGENTS.includes('forecastor')
    || ENABLED_AGENTS.includes('dash')
  ) {
    data.analysisFileIds = bootstrapAnalysisFile();
  }
  return data;
}

export function teardown(data) {
  console.log(`[teardown] Test started at ${data.startedAt} finished.`);
}
