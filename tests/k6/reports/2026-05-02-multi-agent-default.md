# Multi-agent benchmark — 2026-05-02 — default

Concurrent load against five agents (`dash`, `flash`, `forecastor`,
`modeler`, `querier`) on the `default` profile for 5 minutes. First
multi-agent run after the on-demand/spot rebalance work
(memory-aware HPAs, right-sized requests, `DoNotSchedule maxSkew:1`
zone spread, descheduler).

---

## System under test

| | |
|---|---|
| Cluster | `arn:aws:eks:us-east-1:548772673111:cluster/finaiance-cluster` |
| Region | `us-east-1` |
| Nodes (start of run) | 2 × `m7g.xlarge` (1 SPOT us-east-1a, 1 ON_DEMAND us-east-1b) |
| Memory at run start | spot 51% / on-demand 63% |
| Pod placement (multi-replica deploys) | 1 / 1 across AZs (verified) |
| Descheduler | Configured (`infra/descheduler.tf`); not yet deployed at run time |

### Per-agent workload

| Agent | Namespace | HPA min/max | HPA metrics (post-changes) | Resources (req / lim) | Notes |
|---|---|---|---|---|---|
| querier | `querier` | 1 / 3 | CPU 75% + mem 80% | cpu 150m / 500m · mem 800Mi / 2Gi | toolbox gw is upstream |
| modeler | `modeler` | 1 / 3 | CPU 85% + mem 80% | cpu 50m / 500m · mem 360Mi / 512Mi | Consumes `analysisFileIds` |
| forecastor (workspace) | `forecastor` | — (replicas: 1) | — | cpu 50m / 200m · mem 600Mi / 1.5Gi | Proxies to forecastor-agent |
| forecastor-agent | `forecastor` | — (replicas: 1) | — | cpu 50m / 300m · mem 360Mi / 512Mi | Internal `X-API-Key` |
| flash | `flash` | 1 / 4 | CPU 80% + mem 80% | cpu 50m / 1000m · mem 512Mi / 1.5Gi | RWO PVC anchored to on-demand AZ |
| dash | `dash` | — (replicas: 1, no HPA) | — | cpu 100m / 1000m · mem 200Mi / 500Mi | LLM-bound |
| agents-backend (gateway) | `agents-backend` | 2 / 6 | CPU 75% + mem 80% | cpu 100m / 500m · mem 800Mi / 1.5Gi | `RATE_LIMIT_PER_MINUTE=5000` |

Downstream:

| Hop | Replicas | Notes |
|---|---|---|
| toolbox `api-gateway` | 2 (HPA 2/4, CPU 75% + mem 80%) | `RATE_LIMIT_PER_MINUTE=2000` |
| toolbox backend (`:5000`) | 1 | RWO PVC blocks horizontal scaling |
| OpenAI (`gpt-4o`, `gpt-5-mini`) | — | Org-wide TPM + plan quota |

---

## Workload

| | |
|---|---|
| Tool | k6 (InfluxDB v1 output → local Grafana) |
| Test entry | `tests/k6/main.js` |
| Profile | `default` (executor: `constant-vus`) |
| Enabled agents | `deepResearch,querier,modeler,flash,forecastor,dash` (deepResearch entry commented out → 5 active) |
| Total VUs | **100** |
| Duration | 5 m + 1 m graceful stop |
| Per-VU think time | 0 |

VU split (matches realistic weighting in [config.js:61-68](../config.js#L61-L68)):

| Scenario | VUs | Endpoint |
|---|---|---|
| querier | 30 | `POST /api/querier/chats/{chat_id}/query` (SSE) |
| forecastor | 20 | `POST /api/forecastor/chats/{chat_id}/forecast` (SSE) — 6-step UI flow |
| modeler | 20 | `POST /api/modeler/chats/{chat_id}/analyze` (SSE) |
| flash | 15 | Multi-step: outlines_stream, prepare, presentation_stream, autosave |
| dash | 15 | `POST /api/dash/.../generate` (SSE) |

Invocation:

```bash
docker compose -f docker-compose.yml up -d
k6 run --out influxdb=http://localhost:8086/k6 \
  -e LOAD_PROFILE=default \
  main.js
```

---

## Results

Run wrapped at 6 m 02.1 s. **Overall verdict: failed thresholds.** Global
`http_req_failed` 11.73% (limit 5%) and `checks` rate 90.62% (limit 95%).

### Pass / fail vs thresholds

| Threshold | Limit | Measured | Result |
|---|---|---|---|
| `http_req_failed` (global) | < 5% | **11.73%** | ✗ |
| `checks` rate | > 95% | **90.62%** | ✗ |
| `http_req_failed{agent:dash}` | < 2% | **31.51%** | ✗ |
| `http_req_failed{agent:modeler}` | < 2% | **18.39%** | ✗ |
| `http_req_failed{agent:flash}` | < 2% | **11.61%** | ✗ |
| `http_req_failed{agent:querier}` | < 2% | **10.69%** | ✗ |
| `http_req_failed{agent:forecastor}` | < 2% | **6.59%** | ✗ |
| `http_req_failed{agent:deep-research}` | < 2% | 0.00% | ✓ (no traffic) |
| `agent_errors{agent:flash,status:sse_error}` | < 5 | **18** | ✗ |
| `agent_errors{agent:querier,status:sse_error}` | < 5 | 2 | ✓ |
| `agent_errors{agent:forecastor,status:sse_error}` | < 5 | 1 | ✓ |
| `agent_errors{agent:dash,status:sse_error}` | < 5 | 0 | ✓ |
| `agent_latency{agent:querier}` p95 | < 15 s | **31.81 s** | ✗ |
| `agent_latency{agent:querier}` p99 | < 45 s | **53.85 s** | ✗ |
| `agent_latency{agent:flash}` p95 | < 480 s | 36.52 s | ✓ |
| `agent_latency{agent:forecastor}` p95 | < 240 s | 29.31 s | ✓ |
| `agent_latency{agent:forecastor}` p99 | < 300 s | 1 m 4 s | ✓ |
| `agent_latency{agent:modeler}` p95 | < 120 s | 47.35 s | ✓ |
| `agent_latency{agent:dash}` p95 | < 240 s | 1 m 50 s | ✓ |
| `agent_latency{agent:dash}` p99 | < 300 s | 2 m 0 s | ✓ |
| `http_req_duration{agent:flash,step:create}` p95 | < 3 s | **10.49 s** | ✗ |
| `http_req_duration{agent:dash,step:list_dashboards}` p95 | < 2 s | **10.4 s** | ✗ |
| `http_req_duration{agent:forecastor,step:get_conversation}` p95 | < 3 s | 3.13 s | ✗ |
| `http_req_duration{agent:forecastor,step:list_chats_post}` p95 | < 2 s | 2.21 s | ✗ |
| `http_req_duration{agent:forecastor,step:list_chats}` p95 | < 2 s | 8.4 s | ✗ |
| `http_req_duration{agent:forecastor,step:list_conversations_post}` p95 | < 2 s | 6.42 s | ✗ |
| `http_req_duration{agent:forecastor,step:list_conversations_pre}` p95 | < 2 s | 12.47 s | ✗ |

### Latency / throughput

| Metric | Value |
|---|---|
| Total HTTP requests | 2,880 (7.95 req/s) |
| Iterations completed | 1,417 (3.91 it/s) — 11 interrupted |
| Iteration duration | avg 21.73 s · p95 1 m 6 s · p99 1 m 53 s · max 2 m 11 s |
| Checks total | 3,828 — 3,469 ✓ / 359 ✗ (90.62% pass) |
| Global agent_latency | avg 10.69 s · p95 38.9 s · p99 1 m 29 s · max 2 m 9 s |
| Data received | 502 MB (1.4 MB/s) |
| Data sent | 3.8 MB (11 kB/s) |
| VUs | up to 100 (vus_max 100) |

### Per-agent breakdown

| Agent | Reqs | Fail rate | Latency p95 | Latency p99 | Worst step | SSE errors |
|---|---|---|---|---|---|---|
| **dash** | 238 | **31.51%** ✗ | 1 m 50 s | 2 m 0 s | `generate` 2xx 24% (17/52) — also `list_dashboards` p95 10.4 s | 0 |
| **modeler** | 299 | **18.39%** ✗ | 47.35 s | 1 m 24 s | `analyze` 2xx 81% (244/55) | n/a (single endpoint) |
| **flash** | 551 | 11.61% ✗ | 36.52 s | 42.25 s | `create` p95 10.49 s; `presentation_stream` 2xx 81% | 18 |
| **querier** | 636 | 10.69% ✗ | 31.81 s | 53.85 s | `query` 2xx 89% (568/68) | 2 |
| **forecastor** | 1,152 | 6.59% ✗ | 29.31 s | 1 m 4 s | every list/get step ≥ 2 s p95 (gateway-bound) | 1 |
| deep-research | 0 | n/a | n/a | n/a | (commented out in main.js) | 0 |

### What stands out

- **`dash.generate` is the worst offender** by a wide margin: 24% success
  (17 ✓ / 52 ✗ on the 2xx check) drove dash's overall fail rate to 31.51%.
  Yet `agent_errors{agent:dash,status:sse_error}` was 0 — meaning the
  failures are HTTP-level (5xx / 4xx) and the SSE stream itself never
  opened, so the per-agent SSE threshold passed while the agent was in
  fact unhealthy. This is hidden by the threshold layout. Worth promoting
  the dash 2xx check into a hard threshold for next run.
- **Querier latency missed by 2×.** p95 31.81 s vs 15 s target, p99 53.85 s
  vs 45 s target. Same gateway → toolbox path that ramp25 saturated;
  rebalance work didn't change steady-state latency.
- **Forecastor's slow steps are the gateway-side list endpoints**, not
  the SSE forecast itself. `list_conversations_pre` p95 12.47 s and
  `list_chats` p95 8.4 s point at agents-backend or its DB, not the
  forecastor service.
- **Flash created 18 SSE errors** (threshold limit 5) — entirely
  consistent with the OpenAI quota exhaustion in error class 1; flash is
  the heaviest token consumer.
- **Dash `list_dashboards` p95 10.4 s** — 5× the 2-second target. Likely
  Supabase or agents-backend rather than dash itself.

---

## Errors observed during the run

Five distinct error classes appeared. Listed in chronological order with
representative timestamps (`Tnnn` = seconds since k6 start).

### 1. OpenAI 429 `insufficient_quota` — billing exhaustion (T+17s onward)

Highest-frequency error of the run. First hits at T+17s and continues
intermittently throughout. Pattern:

```
[flash.outlines_stream] sse failure status=200 body=event: response
data: {"type":"error","detail":"OpenAI API error: Error code: 429 -
{'error': {'message': 'You exceeded your current quota...',
'type': 'insufficient_quota','code': 'insufficient_quota'}}"}
```

Affected:
- `flash.outlines_stream` — many (every flash iteration ate quota).
- `flash.prepare` — surfaced as HTTP 500 (`Flash service error: …429…`).
- `flash.presentation_stream` — same pattern, mid-stream error event.
- Some bleed-through to other agents that use the same OpenAI org key.

**Root cause:** OpenAI plan quota exhausted, not a cluster issue. Same
billing condition flagged in the prior session.

**Action:** top up the OpenAI account or rotate to a key on a different
plan tier before the next run. Flash's outlines_stream alone burned
through enough quota that multiple agents went unhealthy in parallel.
Until this is fixed, flash benchmarks are non-representative.

### 2. HTTP/2 stream resets — pod restart cascade (T+132s and T+180–186s)

A burst of `stream error: stream ID N; INTERNAL_ERROR; received from peer`
hit ~simultaneously across multiple agents at T+132s, then again at
T+180–186s. Each burst affected querier, forecastor, flash, and dash in
parallel.

```
WARN[0132] Request Failed  error="stream error: stream ID 17; INTERNAL_ERROR; received from peer"
WARN[0132] [querier.query] status=0 ...
WARN[0132] [forecastor.forecast] status=0 ...
WARN[0132] [flash.presentation_stream] status=0 ...
WARN[0132] [dash.generate] status=0 ...
```

`status=0` from k6 means the SSE stream was open and receiving data when
the server-side TCP/HTTP-2 connection was reset. The flood across
multiple unrelated agent endpoints in the same second is the signature of
a **pod OOMKill restart cascade**:

1. A pod hits its memory limit → OOMKilled.
2. Container restarts, all in-flight SSE streams to that pod TCP-reset
   simultaneously.
3. Readiness probe fails for several seconds → upstream agents-backend
   gets 503 Service Unavailable.
4. Once readiness recovers, normal traffic resumes.

The two bursts (T+132, T+180–186) suggest two separate restart events.

**Same pattern as the prior [2026-04-28 querier-ramp25 run](./2026-04-28-querier-ramp25.md).**
The rebalance work shifted the AZ split (good), but did not raise per-pod
memory ceilings — under combined 5-agent load, individual pods still hit
their limit.

### 3. HTTP 503 service unavailable — backend lookup of restarted pod (T+137s, T+145s, T+168s, T+175s, T+181s)

```
WARN[0137] [flash.outlines_stream]   status=200 body=...{"detail":"Flash service unavailable: "}
WARN[0145] [modeler.analyze]         status=503 body={"detail":"Modeler Agent service unavailable: "}
WARN[0168] [querier.query]           status=200 body=...{"event":"error","data":{"error":"Querier service unavailable. ..."}}
WARN[0175] [modeler.analyze]         status=503 body={"detail":"Modeler Agent service unavailable: "}
```

Lagging follow-on from class 2: agents-backend's HTTPX client to the
downstream service hit ConnectionError while the target pod was restarting.
The `flash.outlines_stream` 503 is wrapped in a 200 SSE because the agents-
backend already opened the SSE stream and emitted a fallback error event.

**Same root cause as class 2.** Counts as separate symptom because k6
sees these as `agent_errors{status:sse_error}` rather than as transport
failures.

### 4. HTTP 500 `[Errno 32] Broken pipe` (T+98s, T+101s)

```
WARN[0098] [flash.autosave]   status=500 body={"detail":"[Errno 32] Broken pipe"}
WARN[0101] [querier.query]    status=500 body={"detail":"[Errno 32] Broken pipe"}
```

Server tried to write to a TCP socket the client (k6 VU) had already
closed. Likely caused by a previous SSE failure (class 1 or 2) tripping
the VU's iteration timeout, which closed the connection mid-write.

Symptom of the cascade, not an independent failure.

### 5. HTTP 404 stale CSV lookup — modeler (T+92s)

```
WARN[0092] [modeler.analyze]  status=404 body={"detail":"No valid Modeler files found
                                              for IDs: ['0b228fce-0622-4de6-992a-dfbdb8f317cf']"}
```

The fixture upload at T+2s **succeeded** with that exact file id (visible in
setup logs). One modeler iteration later failed to resolve the same id
during `analyze`. Likely Supabase pool exhaustion in modeler's
`fetch_file_metadata` returning `None` silently → 404 surface. Same
behavior diagnosed in the prior session.

Single occurrence in this run — not load-correlated, but worth fixing
because it leaks an internal failure as a 404 with misleading wording
("No valid file" when the issue is "could not look up the file").

---

## Reference numbers

| Date | Profile | Concurrent agents | Total VUs | Reqs | Iterations | Global fail rate | Querier p95 | Mode | OpenAI status | Pod restart cascade |
|---|---|---|---|---|---|---|---|---|---|---|
| **2026-05-02** | default | 5 (dash, flash, forecastor, modeler, querier) | 100 | 2,880 | 1,417 | **11.73%** | **31.81 s** | constant-vus | quota exhausted | yes (T+132, T+180) |
| 2026-04-30 | users10 | 1 (querier only) | 100 | — | — | — | — | constant-vus | OK | none |
| 2026-04-28 | ramp25 | 1 (querier only) | 20 (peak) | — | — | — | — | ramping-vus | n/a | yes |

See [2026-04-30-querier-users10.md](./2026-04-30-querier-users10.md) and
[2026-04-28-querier-ramp25.md](./2026-04-28-querier-ramp25.md) for the
single-agent baselines.

---

## Constraints / known bottlenecks at run time

1. **OpenAI quota exhausted.** Dominates flash and bleeds into any agent
   sharing the org key. Top up before re-running.
2. **Single-replica downstreams** still in place: forecastor / forecastor-agent /
   dash / toolbox backend / flash. Any one of these OOMKilling restarts
   that whole agent path.
3. **Flash RWO PVC** anchors all 4 flash replicas to the on-demand node;
   HPA scaling is structurally bounded. EFS migration is the only fix.
4. **Memory-aware HPAs** are now configured but *reaction time* is bounded
   by metrics-server scrape interval (~30 s) + HPA's stabilization
   window. Under a sudden 100-VU spike, individual pods can OOM faster
   than the controller can react.
5. **Descheduler not yet applied** at run time. Will help on the *next*
   run by evicting pods from over-utilized nodes — won't prevent
   in-iteration OOM but will keep the imbalance from compounding.

---

## Recommended next runs

In this order:

1. **Investigate `dash.generate` 76% failure rate.** The SSE-error
   threshold passed (count=0) but 52 of 69 requests failed at the HTTP
   layer. Pull `kubectl logs deploy/dash -n dash` and agents-backend
   gateway logs over the run window. This is a new finding from this run
   that the live log didn't make obvious.
2. **Promote dash 2xx into a hard threshold.** Add
   `http_req_failed{agent:dash}` (already there but split per-step) and
   `agent_check_pass{agent:dash,step:generate}` to thresholds so the next
   run can't pass when dash is silently broken.
3. **Fix OpenAI quota.** 18 flash SSE errors trace directly to it. Until
   done, flash numbers are noise.
4. **Apply `infra/descheduler.tf`** before the re-run.
5. **Querier latency is the next ceiling.** p95 31.81 s vs 15 s target —
   double the budget. After (1)–(4), bisect: is it the toolbox backend
   single-replica RWO PVC, or agents-backend gateway latency? A
   `users10` querier-only run after the rebalance gives the cleanest
   signal.
6. **Forecastor's slow list endpoints** (`list_conversations_pre` p95
   12.47 s, `list_chats` p95 8.4 s) are agents-backend / DB, not the
   forecastor service. Profile the gateway routes once dash and querier
   are stable.
7. **If pod restart cascade recurs:** raise individual memory limits on
   the offenders and re-evaluate. Memory limits are per-pod ceilings —
   orthogonal to the AZ rebalance work.
8. **Track which pods OOMKilled** after the next run:

   ```bash
   kubectl get events --all-namespaces \
     --field-selector reason=OOMKilling \
     --sort-by='.lastTimestamp'
   ```

---

## Appendix A — error counts (final summary)

Reconciled against the k6 totals (`agent_errors` + 2xx check failures):

| Error class | Count | Time band |
|---|---|---|
| `agent_errors{agent:flash,status:sse_error}` | 18 | spread across run |
| `agent_errors{agent:querier,status:sse_error}` | 2 | T+132s, T+180s bursts |
| `agent_errors{agent:forecastor,status:sse_error}` | 1 | T+132s burst |
| HTTP 4xx/5xx (across all agents) | 338 | (matches `http_req_failed` 11.73% × 2880) |
| Failed 2xx checks | 359 | (`checks_failed`) |
| Iterations interrupted at run end | 11 | T+300s graceful stop |

By agent, failed HTTP requests:

| Agent | Failed | Total | Rate |
|---|---|---|---|
| dash | 75 | 238 | 31.51% |
| modeler | 55 | 299 | 18.39% |
| flash | 64 | 551 | 11.61% |
| querier | 68 | 636 | 10.69% |
| forecastor | 76 | 1,152 | 6.59% |
| deep-research | 0 | 0 | n/a |

## Appendix B — final k6 summary

```
█ THRESHOLDS

  agent_errors{agent:dash,status:sse_error}        ✓ 'count<5' count=0
  agent_errors{agent:deep-research,status:sse_error} ✓ 'count<5' count=0
  agent_errors{agent:flash,status:sse_error}       ✗ 'count<5' count=18
  agent_errors{agent:forecastor,status:sse_error}  ✓ 'count<5' count=1
  agent_errors{agent:querier,status:sse_error}     ✓ 'count<5' count=2

  agent_latency{agent:dash}                        ✓ p(95)<240000  p(95)=1m50s
                                                   ✓ p(99)<300000  p(99)=2m0s
  agent_latency{agent:deep-research}               ✓ p(95)<180000  p(95)=0s
  agent_latency{agent:flash}                       ✓ p(95)<480000  p(95)=36.52s
  agent_latency{agent:forecastor}                  ✓ p(95)<240000  p(95)=29.31s
                                                   ✓ p(99)<300000  p(99)=1m4s
  agent_latency{agent:modeler}                     ✓ p(95)<120000  p(95)=47.35s
  agent_latency{agent:querier}                     ✗ p(95)<15000   p(95)=31.81s
                                                   ✗ p(99)<45000   p(99)=53.85s

  checks                                           ✗ rate>0.95     rate=90.62%
  http_req_failed                                  ✗ rate<0.05     rate=11.73%
    {agent:dash}                                   ✗ rate<0.02     rate=31.51%
    {agent:deep-research}                          ✓ rate<0.02     rate=0.00%
    {agent:flash}                                  ✗ rate<0.02     rate=11.61%
    {agent:forecastor}                             ✗ rate<0.02     rate=6.59%
    {agent:modeler}                                ✗ rate<0.02     rate=18.39%
    {agent:querier}                                ✗ rate<0.02     rate=10.69%

█ TOTAL RESULTS

  checks_total ......: 3828   10.571201/s
  checks_succeeded ..: 90.62% 3469 / 3828
  checks_failed .....: 9.37%  359 / 3828

  Top check failures (✓ pass / ✗ fail):
    dash.generate: 2xx                  17 / 52   (24%)
    forecastor.list_chats: 2xx          214 / 24  (89%)
    dash.list_dashboards: 2xx           78 / 23   (77%)
    flash.create: 2xx                   127 / 26  (83%)
    forecastor.list_conversations_pre: 2xx 197 / 17 (92%)
    flash.outlines_stream: 2xx          118 / 8   (93%)
    flash.outlines_stream: sse-success  103 / 15  (87%)
    querier.query: 2xx                  568 / 68  (89%)
    querier.query: sse-success          566 / 2   (99%)
    flash.prepare: 2xx                  95 / 8    (92%)
    forecastor.forecast: 2xx            172 / 25  (87%)
    modeler.analyze: 2xx                244 / 55  (81%)
    flash.presentation_stream: 2xx      77 / 18   (81%)
    flash.autosave: 2xx                 70 / 4    (94%)

  agent_latency  avg=10.69s  med=4.52s   p(95)=38.9s   p(99)=1m29s   max=2m9s
  http_req_duration  avg=10.68s  med=4.51s   p(95)=38.9s   p(99)=1m29s   max=2m9s
  http_req_failed   11.73%  338 / 2880
  http_reqs         2880    7.953255/s

  iteration_duration  avg=21.73s  p(95)=1m6s  p(99)=1m53s   max=2m11s
  iterations         1417   3.913112/s
  vus                max=100  vus_max=100

  data_received     502 MB  1.4 MB/s
  data_sent         3.8 MB  11 kB/s

running (6m02.1s), 000/100 VUs, 1417 complete and 11 interrupted iterations
  dash       ✓ 15 VUs  5m0s
  flash      ✓ 15 VUs  5m0s
  forecastor ✓ 20 VUs  5m0s
  modeler    ✓ 20 VUs  5m0s
  querier    ✓ 30 VUs  5m0s
```
