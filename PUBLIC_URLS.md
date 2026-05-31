# Public URLs

All public hostnames exposed by the Kubernetes cluster. Most come from `Ingress` resources under [k8s/](k8s/); a few are produced by Helm-chart `ingress` values in [infra/](infra/) (ArgoCD, Grafana). Every entry below is served by the AWS Load Balancer Controller (`ingressClassName: alb`), `internet-facing` scheme, and joined into a single shared ALB via the `alb.ingress.kubernetes.io/group.name: finaiance-public` annotation. Listeners are HTTP `80` (redirected) and HTTPS `443`; TLS is terminated at the ALB using ACM certificates.

> The legacy `*-aws.finaiance.com` hostnames have been retired. Only `infisical-aws.finaiance.com` remains, because the cluster-wide secrets pipeline (ESO `ClusterSecretStore.hostAPI` in every `secret-store.yml`) and Infisical's own `SITE_URL`/`HOST` are pinned to that hostname.

## Overview

| Host | Group order | Service (namespace) | Manifest |
|---|---|---|---|
| `app.finaiance.com` | 10 | `agents-ui` (agents-ui) | [k8s/agents-ui/ingress-alb.yml](k8s/agents-ui/ingress-alb.yml) |
| `api.finaiance.com` | 20 | `agents-backend-service` (agents-backend) | [k8s/agents-backend/ingress-alb.yml](k8s/agents-backend/ingress-alb.yml) |
| `workspace.finaiance.com` | 20 | `workspace-service` (workspace) | [k8s/workspace/ingress-alb.yml](k8s/workspace/ingress-alb.yml) |
| `supa.finaiance.com` | 30 | `kong` (supabase) | [k8s/supabase/supabase-kong/ingress-alb.yml](k8s/supabase/supabase-kong/ingress-alb.yml) |
| `supabasestudio.finaiance.com` | 30 | `kong` (supabase) | [k8s/supabase/supabase-kong/ingress-alb.yml](k8s/supabase/supabase-kong/ingress-alb.yml) |
| `infisical.finaiance.com`, `infisical-aws.finaiance.com` | 40 | `infisical-backend` (infisical) | [k8s/infisical/ingress-alb.yml](k8s/infisical/ingress-alb.yml) |
| `clickhouse.finaiance.com` | 40 | `clickhouse-service` (clickhouse) | [k8s/clickhouse/ingress-alb.yml](k8s/clickhouse/ingress-alb.yml) |
| `models.finaiance.com` | 50 | multiple model services (models) | [k8s/models/ingress-alb.yml](k8s/models/ingress-alb.yml) |
| `argocd.finaiance.com` | _(unset)_ | `argocd-server` (argocd) | [infra/argocd.tf](infra/argocd.tf) |
| `monitoring.finaiance.com` | _(unset)_ | `prometheus-grafana` (monitoring) | [infra/prometheus.tf](infra/prometheus.tf) |
| `langfuse.finaiance.com` | 60 | `langfuse-web` (langfuse) | [k8s/langfuse/langfuse-web/ingress-alb.yml](k8s/langfuse/langfuse-web/ingress-alb.yml) |

> `group.order` controls listener-rule ordering on the shared ALB; lower numbers are evaluated first.

## Host details

### `app.finaiance.com`
Frontend SPA for the agents UI. Defined in [k8s/agents-ui/ingress-alb.yml](k8s/agents-ui/ingress-alb.yml).

| Path | Backend | Port |
|---|---|---|
| `/` (Prefix) | `agents-ui` | 3000 |

ACM cert: `arn:aws:acm:us-east-1:548772673111:certificate/cb742bc7-3105-448e-9544-e24b2f0fd7fa`.

### `api.finaiance.com`
Public API for the agents backend. Defined in [k8s/agents-backend/ingress-alb.yml](k8s/agents-backend/ingress-alb.yml).

| Path | Backend | Port |
|---|---|---|
| `/` (Prefix) | `agents-backend-service` | 8000 |

ACM cert: `arn:aws:acm:us-east-1:548772673111:certificate/70715807-d0ba-451f-853a-a18f643a0a37`.

### `workspace.finaiance.com`
Workspace service. Defined in [k8s/workspace/ingress-alb.yml](k8s/workspace/ingress-alb.yml).

| Path | Backend | Port |
|---|---|---|
| `/` (Prefix) | `workspace-service` | 8004 |

ACM cert (SAN bundle, shared with clickhouse + infisical): `arn:aws:acm:us-east-1:548772673111:certificate/7549a713-f0a7-47dd-b225-d348c5c81d6d`.

### `supa.finaiance.com`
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

ALB idle timeout is bumped to `3600s` (`load-balancer-attributes: idle_timeout.timeout_seconds=3600`) to accommodate Realtime connections. ACM certs: `arn:aws:acm:us-east-1:548772673111:certificate/88215d99-51b8-4975-925a-a4e49317907d` (`supabasestudio`), `arn:aws:acm:us-east-1:548772673111:certificate/7c4ec2ee-e037-47a7-a262-2de77d06b6a5` (`supa`).

### `supabasestudio.finaiance.com`
Supabase Studio UI, also routed via Kong on the same ingress as `supa.finaiance.com`.

| Path | Backend | Port |
|---|---|---|
| `/` (Prefix) | `kong` | 8000 |

### `infisical.finaiance.com` / `infisical-aws.finaiance.com`
Self-hosted Infisical (secrets manager). Defined in [k8s/infisical/ingress-alb.yml](k8s/infisical/ingress-alb.yml). This is the cluster-wide secret source — every service's `secret-store.yml` references it via `hostAPI`. The `-aws` hostname is retained because Infisical's `SITE_URL`/`HOST`/`SITE_DOMAIN` and every ESO `ClusterSecretStore.hostAPI` are pinned to it.

| Path | Backend | Port |
|---|---|---|
| `/` (Prefix) | `infisical-backend` | 8080 |

ACM certs: bare cert is in the shared bundle `arn:aws:acm:us-east-1:548772673111:certificate/7549a713-f0a7-47dd-b225-d348c5c81d6d`; the `-aws` cert is `arn:aws:acm:us-east-1:548772673111:certificate/6063f9cf-0450-4255-ba44-cb172e326f6c` (originally issued with clickhouse-aws + workspace-aws SANs, both retired but kept on the cert to preserve the ARN).

### `clickhouse.finaiance.com`
ClickHouse HTTP interface. Defined in [k8s/clickhouse/ingress-alb.yml](k8s/clickhouse/ingress-alb.yml).

| Path | Backend | Port |
|---|---|---|
| `/` (Prefix) | `clickhouse-service` | 8123 |

ACM cert (shared bundle): `arn:aws:acm:us-east-1:548772673111:certificate/7549a713-f0a7-47dd-b225-d348c5c81d6d`.

### `models.finaiance.com`
Model-serving gateway with per-service path prefixes and ALB URL rewrites. Defined in [k8s/models/ingress-alb.yml](k8s/models/ingress-alb.yml).

| Path | Backend | Port | Rewrite |
|---|---|---|---|
| `/stt/` | `stt-service` | 8000 | `^/stt(?:/(.*))?$` → `/$1` |
| `/reranker/` | `reranker-service` | 8787 | `^/reranker(?:/(.*))?$` → `/$1` |
| `/ocr/deepseek/` | `ocr-service` | 8000 | `^/ocr/deepseek/ocr(?:/(.*))?$` → `/$1` |

Health check: `GET /health` (interval 30s, timeout 10s). ACM cert: `arn:aws:acm:us-east-1:548772673111:certificate/5f39da0b-80ba-43e8-856e-fc1371f87d53`.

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

ACM cert: `arn:aws:acm:us-east-1:548772673111:certificate/e0dd1708-b101-4d15-bd59-17fb0b3d4b60` (originally bundled with `models-aws`; the `models-aws` SAN is kept on the cert to preserve the ARN even though the host is retired). Prometheus retains 15d on a `gp3` PVC; `serviceMonitorSelectorNilUsesHelmValues=false` so any `ServiceMonitor` in the cluster is picked up regardless of release labels.

## Notes

- **No `Service type: LoadBalancer`**: All public access is through the shared ALB. Confirmed by grepping for `type: LoadBalancer` across [k8s/](k8s/) (no matches).
- **Internal-only services**: Redis, Qdrant, Neo4j, MinIO, SMTP, in-cluster Prometheus / Alertmanager, etc. have no Ingress and are reachable only in-cluster (or via `kubectl port-forward`). Langfuse's worker / postgres / clickhouse stay in-cluster; only `langfuse-web` is exposed via the ALB.
- **Helm-managed Ingresses**: ArgoCD and Grafana are not under [k8s/](k8s/); their Ingresses come from Helm `values` in [infra/argocd.tf](infra/argocd.tf) and [infra/prometheus.tf](infra/prometheus.tf). To change the host, ACM cert, or annotations, edit the Terraform and `terraform apply`.
- **AWS account / region**: All certs live in `us-east-1` under account `548772673111`.
