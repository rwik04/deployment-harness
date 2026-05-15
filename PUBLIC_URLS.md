# Public URLs

All public hostnames exposed by the Kubernetes cluster. Most come from `Ingress` resources under [k8s/](k8s/); a few are produced by Helm-chart `ingress` values in [infra/](infra/) (ArgoCD, Grafana). Every entry below is served by the AWS Load Balancer Controller (`ingressClassName: alb`), `internet-facing` scheme, and joined into a single shared ALB via the `alb.ingress.kubernetes.io/group.name: finaiance-public` annotation. Listeners are HTTP `80` (redirected) and HTTPS `443`; TLS is terminated at the ALB using ACM certificates.

> **Migration in progress** (Phase 1): the bare-name hosts (`app.finaiance.com`, `api.finaiance.com`, `workspace.finaiance.com`, `supa.finaiance.com`, `infisical.finaiance.com`, `clickhouse.finaiance.com`, `models.finaiance.com`) run in parallel with their `-aws` counterparts. Both resolve to the same ALB and share the same backends; each ingress carries two host rules and the listener carries both certs. Consumers (ESO `secret-store.yml` `hostAPI`, OAuth callbacks, app envs) should be moved to the bare names. The `-aws` names will be removed in Phase 3.

## Overview

| Host | Group order | Service (namespace) | Manifest |
|---|---|---|---|
| `app.finaiance.com`, `app-aws.finaiance.com` | 10 | `agents-ui` (agents-ui) | [k8s/agents-ui/ingress-alb.yml](k8s/agents-ui/ingress-alb.yml) |
| `api.finaiance.com`, `api-aws.finaiance.com` | 20 | `agents-backend-service` (agents-backend) | [k8s/agents-backend/ingress-alb.yml](k8s/agents-backend/ingress-alb.yml) |
| `workspace.finaiance.com`, `workspace-aws.finaiance.com` | 20 | `workspace-service` (workspace) | [k8s/workspace/ingress-alb.yml](k8s/workspace/ingress-alb.yml) |
| `supa.finaiance.com`, `supa-aws.finaiance.com` | 30 | `kong` (supabase) | [k8s/supabase/supabase-kong/ingress-alb.yml](k8s/supabase/supabase-kong/ingress-alb.yml) |
| `supabasestudio.finaiance.com` | 30 | `kong` (supabase) | [k8s/supabase/supabase-kong/ingress-alb.yml](k8s/supabase/supabase-kong/ingress-alb.yml) |
| `infisical.finaiance.com`, `infisical-aws.finaiance.com` | 40 | `infisical-backend` (infisical) | [k8s/infisical/ingress-alb.yml](k8s/infisical/ingress-alb.yml) |
| `clickhouse.finaiance.com`, `clickhouse-aws.finaiance.com` | 40 | `clickhouse-service` (clickhouse) | [k8s/clickhouse/ingress-alb.yml](k8s/clickhouse/ingress-alb.yml) |
| `models.finaiance.com`, `models-aws.finaiance.com` | 50 | multiple model services (models) | [k8s/models/ingress-alb.yml](k8s/models/ingress-alb.yml) |
| `argocd.finaiance.com` | _(unset)_ | `argocd-server` (argocd) | [infra/argocd.tf](infra/argocd.tf) |
| `monitoring.finaiance.com` | _(unset)_ | `prometheus-grafana` (monitoring) | [infra/prometheus.tf](infra/prometheus.tf) |

> `group.order` controls listener-rule ordering on the shared ALB; lower numbers are evaluated first.

## Host details

### `app.finaiance.com` / `app-aws.finaiance.com`
Frontend SPA for the agents UI. Defined in [k8s/agents-ui/ingress-alb.yml](k8s/agents-ui/ingress-alb.yml).

| Path | Backend | Port |
|---|---|---|
| `/` (Prefix) | `agents-ui` | 3000 |

ACM certs (one per host): `arn:aws:acm:us-east-1:548772673111:certificate/5ab27b4b-4753-424d-810c-664133f34318` (`app-aws`), `arn:aws:acm:us-east-1:548772673111:certificate/cb742bc7-3105-448e-9544-e24b2f0fd7fa` (`app`). SNI selects between them.

### `api.finaiance.com` / `api-aws.finaiance.com`
Public API for the agents backend. Defined in [k8s/agents-backend/ingress-alb.yml](k8s/agents-backend/ingress-alb.yml).

| Path | Backend | Port |
|---|---|---|
| `/` (Prefix) | `agents-backend-service` | 8000 |

ACM certs (one per host): `arn:aws:acm:us-east-1:548772673111:certificate/f773ccae-2f6f-4c19-9abf-b2e5f1265086` (`api-aws`), `arn:aws:acm:us-east-1:548772673111:certificate/70715807-d0ba-451f-853a-a18f643a0a37` (`api`).

### `workspace.finaiance.com` / `workspace-aws.finaiance.com`
Workspace service. Defined in [k8s/workspace/ingress-alb.yml](k8s/workspace/ingress-alb.yml).

| Path | Backend | Port |
|---|---|---|
| `/` (Prefix) | `workspace-service` | 8004 |

ACM certs (SAN bundles): `arn:aws:acm:us-east-1:548772673111:certificate/6063f9cf-0450-4255-ba44-cb172e326f6c` covers the `-aws` names for clickhouse/infisical/workspace; `arn:aws:acm:us-east-1:548772673111:certificate/7549a713-f0a7-47dd-b225-d348c5c81d6d` covers the bare names.

### `supa.finaiance.com` / `supa-aws.finaiance.com`
Supabase API surface, fronted by Kong. Defined in [k8s/supabase/supabase-kong/ingress-alb.yml](k8s/supabase/supabase-kong/ingress-alb.yml). All paths route to the `kong` Service on port `8000`.

| Path | Purpose |
|---|---|
| `/auth/v1` | GoTrue auth |
| `/rest/v1` | PostgREST |
| `/graphql/v1` | pg_graphql |
| `/realtime/v1` | Realtime websockets |
| `/storage/v1` | Storage API |
| `/functions/v1` | Edge Functions |
| `/analytics/v1` | Logflare |
| `/pg` | Postgres meta |
| `/sso/saml` | SAML SSO |

ALB idle timeout is bumped to `3600s` (`load-balancer-attributes: idle_timeout.timeout_seconds=3600`) to accommodate Realtime connections. ACM certs: `arn:aws:acm:us-east-1:548772673111:certificate/f9828e74-f70e-4657-879a-245de14b69af` (`supa-aws`), `arn:aws:acm:us-east-1:548772673111:certificate/88215d99-51b8-4975-925a-a4e49317907d` (`supabasestudio`), `arn:aws:acm:us-east-1:548772673111:certificate/7c4ec2ee-e037-47a7-a262-2de77d06b6a5` (`supa`).

### `supabasestudio.finaiance.com`
Supabase Studio UI, also routed via Kong on the same ingress as `supa.finaiance.com` / `supa-aws.finaiance.com`.

| Path | Backend | Port |
|---|---|---|
| `/` (Prefix) | `kong` | 8000 |

### `infisical.finaiance.com` / `infisical-aws.finaiance.com`
Self-hosted Infisical (secrets manager). Defined in [k8s/infisical/ingress-alb.yml](k8s/infisical/ingress-alb.yml). This is the cluster-wide secret source — every service's `secret-store.yml` references it via `hostAPI`. Existing manifests use the `-aws` form; Phase 2 of the rename migrates them to `https://infisical.finaiance.com`.

| Path | Backend | Port |
|---|---|---|
| `/` (Prefix) | `infisical-backend` | 8080 |

ACM certs: see the workspace section above — `infisical` is in the bare bundle (`7549a713-...`) and `infisical-aws` is in the `-aws` bundle (`6063f9cf-...`).

### `clickhouse.finaiance.com` / `clickhouse-aws.finaiance.com`
ClickHouse HTTP interface. Defined in [k8s/clickhouse/ingress-alb.yml](k8s/clickhouse/ingress-alb.yml).

| Path | Backend | Port |
|---|---|---|
| `/` (Prefix) | `clickhouse-service` | 8123 |

ACM certs: see the workspace section above — `clickhouse` is in the bare bundle (`7549a713-...`) and `clickhouse-aws` is in the `-aws` bundle (`6063f9cf-...`).

### `models.finaiance.com` / `models-aws.finaiance.com`
Model-serving gateway with per-service path prefixes and ALB URL rewrites. Defined in [k8s/models/ingress-alb.yml](k8s/models/ingress-alb.yml).

| Path | Backend | Port | Rewrite |
|---|---|---|---|
| `/stt/` | `stt-service` | 8000 | `^/stt(?:/(.*))?$` → `/$1` |
| `/reranker/` | `reranker-service` | 8787 | `^/reranker(?:/(.*))?$` → `/$1` |
| `/ocr/deepseek/` | `ocr-service` | 8000 | `^/ocr/deepseek/ocr(?:/(.*))?$` → `/$1` |

Health check: `GET /health` (interval 30s, timeout 10s). ACM certs: `arn:aws:acm:us-east-1:548772673111:certificate/e0dd1708-b101-4d15-bd59-17fb0b3d4b60` (`models-aws`, SAN-bundled with `monitoring.finaiance.com`), `arn:aws:acm:us-east-1:548772673111:certificate/5f39da0b-80ba-43e8-856e-fc1371f87d53` (`models`). SNI selects between them.

### `argocd.finaiance.com`
ArgoCD UI / API server. Provisioned by the `argo-cd` Helm chart in [infra/argocd.tf](infra/argocd.tf), which sets `global.domain` and renders an Ingress with `ingressClassName: alb` joined into the shared `finaiance-public` group. The chart runs the server with `server.insecure = true` and ALB `backend-protocol: HTTP`, so TLS terminates at the ALB.

| Path | Backend | Port |
|---|---|---|
| `/` (Prefix) | `argocd-server` | 80 |

ACM cert: `arn:aws:acm:us-east-1:548772673111:certificate/f6081d68-3c25-491e-bd5f-250435158974`. This is what auto-syncs every directory under [k8s/](k8s/) — see [k8s/argocd/applicationset.yml](k8s/argocd/applicationset.yml).

### `monitoring.finaiance.com`
Grafana UI for the `kube-prometheus-stack` (Prometheus + Alertmanager + Grafana + node/kube-state exporters). Provisioned by Helm in [infra/prometheus.tf](infra/prometheus.tf) under the `monitoring` namespace; only Grafana is exposed publicly (Prometheus and Alertmanager stay in-cluster and are scraped via their `ServiceMonitor`s).

| Path | Backend | Port |
|---|---|---|
| `/` (Prefix) | `prometheus-grafana` | 80 |

ACM cert: `arn:aws:acm:us-east-1:548772673111:certificate/e0dd1708-b101-4d15-bd59-17fb0b3d4b60` (shared with `models-aws.finaiance.com`). Prometheus retains 15d on a `gp3` PVC; `serviceMonitorSelectorNilUsesHelmValues=false` so any `ServiceMonitor` in the cluster is picked up regardless of release labels.

## Notes

- **No `Service type: LoadBalancer`**: All public access is through the shared ALB. Confirmed by grepping for `type: LoadBalancer` across [k8s/](k8s/) (no matches).
- **Internal-only services**: Langfuse ([k8s/langfuse/](k8s/langfuse/)), Redis, Qdrant, Neo4j, MinIO, SMTP, in-cluster Prometheus / Alertmanager, etc. have no Ingress and are reachable only in-cluster (or via `kubectl port-forward`).
- **Helm-managed Ingresses**: ArgoCD and Grafana are not under [k8s/](k8s/); their Ingresses come from Helm `values` in [infra/argocd.tf](infra/argocd.tf) and [infra/prometheus.tf](infra/prometheus.tf). To change the host, ACM cert, or annotations, edit the Terraform and `terraform apply`.
- **AWS account / region**: All certs live in `us-east-1` under account `548772673111`.
