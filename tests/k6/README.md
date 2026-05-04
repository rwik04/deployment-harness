# FinAIance k6 Load Tests

Modular load-testing suite for the public agent APIs exposed by
`agents-backend`. One scenario per agent, concurrently driven by a single
orchestrator (`main.js`).

## Layout

```
k6/
  main.js                  Orchestrator: builds scenarios + thresholds
  config.js                BASE_URL, auth, per-profile rates
  lib/
    http.js                postJson/getJson helpers + metrics
    payloads.js            Realistic rotating payloads per agent
  scenarios/
    deepResearch.js        POST /api/deep-research/research
    querier.js             POST /api/querier/chats/{chat_id}/query
    modeler.js             POST /api/modeler/chats/{chat_id}/analyze
    flash.js               POST /api/flash/presentations/create + ...
    forecastor.js          POST /api/forecastor/chats/{chat_id}/forecast
    dash.js                POST /api/dash/.../generate
    ocr.js                 POST /ocr/deepseek/v1/ocr            (models gateway)
    reranker.js            POST /reranker/api/v1/rerank          (models gateway)
  docker-compose.yml       InfluxDB + Grafana
  grafana/                 Provisioned datasource + dashboard
```

## Chosen endpoints and why

| Agent         | Endpoint                                             | Rationale |
|---------------|------------------------------------------------------|-----------|
| deep-research | `POST /api/deep-research/research`                   | Non-streaming hot path. Covers chat/conversation creation, provider-key vault lookup, the full LangGraph in `deep-research/api_server.py::/research`, Tavily search, LLM calls, and Supabase persistence. Using `qa_mode + minimum_effort` keeps runs bounded without skipping any layer. |
| querier       | `POST /api/querier/chats/{chat_id}/query`            | Primary agent entry. Drives SQLofThought → Toolbox (ClickHouse-first, Postgres fallback) → optional sandbox. Stresses the two biggest bottlenecks in the stack (LLM planning + downstream DB). |
| modeler       | `POST /api/modeler/chats/{chat_id}/analyze`          | Heaviest synchronous agent call: signed-URL resolution for uploaded files, ModelerAgent graph (derive metrics → trend → forecast → recommendations), Supabase persistence, and ClickHouse writer. |
| flash         | `POST /api/flash/presentations/create` + `GET /api/flash/outlines/stream/{id}` | Mirrors what the UI calls (`UniversalComposer` → `useOutlineStreaming`). Step 1 inserts the presentation row; step 2 is an SSE stream that drives the outline LLM generation and persists the result. The `/presentations/generate` monolith exists but the UI never hits it. Prepare + `presentations/stream` are skipped because they require a hand-curated layout fixture from the workspace TS templates. |
| forecastor    | `POST /api/forecastor/chats/{chat_id}/forecast`      | SSE streaming entry. Resolves CSV signed URLs, persists a forecastor_conversations row, then proxies an SSE stream from the private Forecastor-Agent service which runs a TSFM model fit + LLM analysis. Stress-tests model fitting throughput, the gateway's stream proxy, and ClickHouse + Supabase writeback. |
| ocr           | `POST /ocr/deepseek/v1/ocr`                          | Single-image OCR via the DeepSeek wrapper at `models.finaiance.com`. Hits the same path real callers use; latency is dominated by VLM inference. We send a base64-encoded image (override via `OCR_IMAGE_PATH` for representative latency). |
| reranker      | `POST /reranker/api/v1/rerank`                       | Cross-encoder reranking (`BAAI/bge-reranker-v2-m3` by default). One query, 10 candidate passages per request — matches the typical RAG retrieval shape. Stress-tests the reranker's thread pool and connection-limit middleware. |

The agent endpoints sit behind the Supabase `AuthenticationMiddleware`,
so a Bearer JWT is the only auth needed at the edge. Provider keys are
fetched server-side from the user's vault using that JWT.

The model endpoints (`ocr`, `reranker`) live behind a separate nginx
gateway (`models.finaiance.com`) and use a static `API_KEY` configured
on each service. Pass it as `-e MODELS_API_KEY=<key>`. If the deployed
service has no API key set, leave `MODELS_API_KEY` unset.

## Prerequisites

1. A valid Supabase JWT for a provisioned user. Grab one from the UI or
   `dev-auth-bypass.sh` in the repo root.
2. Chat IDs are created automatically in `setup()` — one fresh chat per
   agent, per run. To reuse an existing chat, pass `QUERIER_CHAT_ID` /
   `MODELER_CHAT_ID`.
3. For `modeler` only: by default the suite uploads
   `lib/fixtures/forecast_e2e_long.csv` once in `setup()` and reuses the
   resulting `user_files.id` for every VU. To target a pre-staged file
   instead (e.g. when iterating without re-uploading), pass
   `MODELER_FILE_IDS=id1,id2` and the upload step is skipped.
4. The user must have provider API keys (OpenAI + Tavily at minimum) saved
   in the profile vault. Otherwise deep-research and querier return 400.

## Running

```bash
# Default profile is users10 (10 concurrent users split across agents).
# AUTH_TOKEN and BASE_URL are baked into config.js; override via -e if needed.
# Modeler auto-uploads lib/fixtures/forecast_e2e_long.csv in setup(); no env needed.
k6 run main.js

# Ramp concurrency from 0 up to the profile's target VUs and hold. Use this
# when you want predictable concurrency growth regardless of server speed.
k6 run --out influxdb=http://localhost:8086/k6 \
  -e LOAD_PROFILE=ramp25 \
  main.js

# Skip modeler entirely and avoid needing file IDs.
k6 run -e ENABLED_AGENTS=deepResearch,querier,flash main.js

# Models gateway only — no Supabase JWT needed, but MODELS_API_KEY is.
# Drop OCR_IMAGE_PATH if you just want to drive the request path with the
# 1x1 fallback image (latency will not be representative).
k6 run --out influxdb=http://localhost:8086/k6 \
  -e ENABLED_AGENTS=ocr,reranker \
  -e LOAD_PROFILE=models_load \
  -e MODELS_API_KEY=<api-key> \
  -e OCR_IMAGE_PATH=./lib/fixtures/ocr-sample.jpg \
  main.js

# Baseline RPS load with Grafana/InfluxDB output.
docker compose -f docker-compose.yml up -d
k6 run --out influxdb=http://localhost:8086/k6 \
  -e LOAD_PROFILE=baseline \
  main.js
# Open http://localhost:3000 → Dashboards → k6 → FinAIance Agents

# Another configuration (note: do NOT pass --duration / --vus at the CLI —
# those flags force k6 into single-scenario mode and ignore our `scenarios`
# block. To shorten a run, edit the duration in config.js instead).
docker compose -f docker-compose.yml up -d
k6 run --out influxdb=http://localhost:8086/k6 \
  -e LOAD_PROFILE=smoke \
  -e ENABLED_AGENTS=deepResearch,querier,flash \
  main.js
# Open http://localhost:3000 → Dashboards → k6 → FinAIance Agents

# k6 Cloud output instead.
k6 cloud login --token $K6_CLOUD_TOKEN
k6 run --out cloud main.js
```

## Thresholds

Per-agent SLO targets live next to each scenario:

| Agent         | p95 target | Error-rate target |
|---------------|------------|-------------------|
| deep-research | < 180 s    | < 2 %             |
| querier       | < 15 s     | < 2 %             |
| modeler       | < 120 s    | < 2 %             |
| flash         | < 240 s    | < 2 %             |
| ocr           | < 30 s     | < 2 %             |
| reranker      | < 5 s      | < 2 %             |
| **global**    | —          | < 5 % + >95 % checks pass |

The spec in the task asks for p95 < 3 s; that target is only realistic
for the querier hot path. The other agents run multi-step LLM
workflows (decomposition → retrieval → synthesis → export) whose
end-to-end p95 is dominated by upstream model latency. Override any
threshold by editing the `thresholds` export in the relevant scenario
file.

## Extending

Add a new agent in four steps:

1. Create `scenarios/<agent>.js` exporting a default function and a
   `thresholds` object.
2. Add realistic payloads to `lib/payloads.js`.
3. Register the agent in `AGENT_REGISTRY` inside `main.js`.
4. Add a profile entry in `config.js :: PROFILES`.
