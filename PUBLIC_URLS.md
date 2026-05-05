# Public URLs

All public hostnames exposed by the Kubernetes cluster, sourced from the `Ingress` resources under [k8s/](k8s/). Every entry below is served by the AWS Load Balancer Controller (`ingressClassName: alb`), `internet-facing` scheme, and joined into a single shared ALB via the `alb.ingress.kubernetes.io/group.name: finaiance-public` annotation. Listeners are HTTP `80` (redirected) and HTTPS `443`; TLS is terminated at the ALB using ACM certificates.

## Overview

| Host | Group order | Service (namespace) | Manifest |
|---|---|---|---|
| `app-aws.finaiance.com` | 10 | `agents-ui` (agents-ui) | [k8s/agents-ui/ingress-alb.yml](k8s/agents-ui/ingress-alb.yml) |
| `api-aws.finaiance.com` | 20 | `agents-backend-service` (agents-backend) | [k8s/agents-backend/ingress-alb.yml](k8s/agents-backend/ingress-alb.yml) |
| `workspace-aws.finaiance.com` | 20 | `workspace-service` (workspace) | [k8s/workspace/ingress-alb.yml](k8s/workspace/ingress-alb.yml) |
| `supa-aws.finaiance.com` | 30 | `kong` (supabase) | [k8s/supabase/supabase-kong/ingress-alb.yml](k8s/supabase/supabase-kong/ingress-alb.yml) |
| `supabasestudio.finaiance.com` | 30 | `kong` (supabase) | [k8s/supabase/supabase-kong/ingress-alb.yml](k8s/supabase/supabase-kong/ingress-alb.yml) |
| `infisical-aws.finaiance.com` | 40 | `infisical-backend` (infisical) | [k8s/infisical/ingress-alb.yml](k8s/infisical/ingress-alb.yml) |
| `clickhouse-aws.finaiance.com` | 40 | `clickhouse-service` (clickhouse) | [k8s/clickhouse/ingress-alb.yml](k8s/clickhouse/ingress-alb.yml) |
| `models-aws.finaiance.com` | 50 | multiple model services (models) | [k8s/models/ingress-alb.yml](k8s/models/ingress-alb.yml) |

> `group.order` controls listener-rule ordering on the shared ALB; lower numbers are evaluated first.

## Host details

### `app-aws.finaiance.com`
Frontend SPA for the agents UI. Defined in [k8s/agents-ui/ingress-alb.yml](k8s/agents-ui/ingress-alb.yml).

| Path | Backend | Port |
|---|---|---|
| `/` (Prefix) | `agents-ui` | 3000 |

ACM cert: `arn:aws:acm:us-east-1:548772673111:certificate/5ab27b4b-4753-424d-810c-664133f34318`.

### `api-aws.finaiance.com`
Public API for the agents backend. Defined in [k8s/agents-backend/ingress-alb.yml](k8s/agents-backend/ingress-alb.yml).

| Path | Backend | Port |
|---|---|---|
| `/` (Prefix) | `agents-backend-service` | 8000 |

ACM cert: `arn:aws:acm:us-east-1:548772673111:certificate/f773ccae-2f6f-4c19-9abf-b2e5f1265086`.

### `workspace-aws.finaiance.com`
Workspace service. Defined in [k8s/workspace/ingress-alb.yml](k8s/workspace/ingress-alb.yml).

| Path | Backend | Port |
|---|---|---|
| `/` (Prefix) | `workspace-service` | 8004 |

ACM cert: `arn:aws:acm:us-east-1:548772673111:certificate/6063f9cf-0450-4255-ba44-cb172e326f6c`.

### `supa-aws.finaiance.com`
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

ALB idle timeout is bumped to `3600s` (`load-balancer-attributes: idle_timeout.timeout_seconds=3600`) to accommodate Realtime connections. ACM certs (SAN bundle): `arn:aws:acm:us-east-1:548772673111:certificate/f9828e74-f70e-4657-879a-245de14b69af`, `arn:aws:acm:us-east-1:548772673111:certificate/88215d99-51b8-4975-925a-a4e49317907d`.

### `supabasestudio.finaiance.com`
Supabase Studio UI, also routed via Kong on the same ingress as `supa-aws.finaiance.com`.

| Path | Backend | Port |
|---|---|---|
| `/` (Prefix) | `kong` | 8000 |

### `infisical-aws.finaiance.com`
Self-hosted Infisical (secrets manager). Defined in [k8s/infisical/ingress-alb.yml](k8s/infisical/ingress-alb.yml). This is the cluster-wide secret source — every service's `secret-store.yml` references it via `hostAPI: https://infisical-aws.finaiance.com`.

| Path | Backend | Port |
|---|---|---|
| `/` (Prefix) | `infisical-backend` | 8080 |

ACM cert: `arn:aws:acm:us-east-1:548772673111:certificate/6063f9cf-0450-4255-ba44-cb172e326f6c`.

### `clickhouse-aws.finaiance.com`
ClickHouse HTTP interface. Defined in [k8s/clickhouse/ingress-alb.yml](k8s/clickhouse/ingress-alb.yml).

| Path | Backend | Port |
|---|---|---|
| `/` (Prefix) | `clickhouse-service` | 8123 |

ACM cert: `arn:aws:acm:us-east-1:548772673111:certificate/6063f9cf-0450-4255-ba44-cb172e326f6c`.

### `models-aws.finaiance.com`
Model-serving gateway with per-service path prefixes and ALB URL rewrites. Defined in [k8s/models/ingress-alb.yml](k8s/models/ingress-alb.yml).

| Path | Backend | Port | Rewrite |
|---|---|---|---|
| `/stt/` | `stt-service` | 8000 | `^/stt(?:/(.*))?$` → `/$1` |
| `/reranker/` | `reranker-service` | 8787 | `^/reranker(?:/(.*))?$` → `/$1` |
| `/ocr/deepseek/` | `ocr-service` | 8000 | `^/ocr/deepseek/ocr(?:/(.*))?$` → `/$1` |

Health check: `GET /health` (interval 30s, timeout 10s). ACM cert: `arn:aws:acm:us-east-1:548772673111:certificate/e0dd1708-b101-4d15-bd59-17fb0b3d4b60`.

## Notes

- **No `Service type: LoadBalancer`**: All public access is through the shared ALB. Confirmed by grepping for `type: LoadBalancer` across [k8s/](k8s/) (no matches).
- **Internal-only services**: ArgoCD ([k8s/argocd/](k8s/argocd/)), Langfuse ([k8s/langfuse/](k8s/langfuse/)), Redis, Qdrant, Neo4j, MinIO, SMTP, etc. have no Ingress and are reachable only in-cluster (or via `kubectl port-forward`).
- **AWS account / region**: All certs live in `us-east-1` under account `548772673111`.
