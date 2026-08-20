# `clusters/preview` — the per-PR preview template

One PR = one ArgoCD Application = this kustomize root, rendered into
`preview-pr-<n>`. Phase 5's ApplicationSet (`pullRequest` generator) supplies
the namespace, the image tags, and a single patch over the `preview-params`
ConfigMap. Everything else is derived from that ConfigMap by `replacements:`.

Measured footprint: **0.32 CPU / 2.6 GiB** per preview — so five or six fit on
one `m7g.2xlarge` alongside the shared tier.

| Workload | Why it's per-PR |
|---|---|
| `agents-backend`, `agents-ui` | the services under test |
| `supabase-auth` (GoTrue) | writes `auth.users` inside this PR's database |
| `supabase-rest` (PostgREST) | serves that database over `/rest/v1` |
| `supabase-kong` | one origin for `/auth/v1` + `/rest/v1`; the browser talks to it |

Everything stateful — Postgres, ClickHouse, Qdrant, Typesense, Redis, MinIO —
comes from `preview-shared`, isolated per PR by database name or key prefix.
That is what keeps a preview at 2.6 GiB rather than the ~23 GiB a full copy of
the platform would need.

## How per-PR values get in

`preview-params` is the single injection point. Six values go in; the
`replacements:` block fans them out to nine places:

```
PR_DATABASE     -> POSTGRES_DB on gotrue, postgrest, agents-backend
PR_PREFIX       -> QDRANT_COLLECTION_PREFIX
PR_SUPABASE_URL -> SUPABASE_URL, NEXT_PUBLIC_SUPABASE_URL
PR_API_URL      -> BACKEND_URL, NEXT_PUBLIC_API_URL
PR_APP_URL      -> GOTRUE_SITE_URL
PR_*_HOST       -> the three Ingress rules
```

The mechanism that makes this work without touching Infisical: **Kubernetes
resolves `env` ahead of `envFrom`.** The bases pull their whole configuration
from an Infisical-backed secret via `envFrom`; appending an `env` entry with
the same name overrides just that key. So previews share one static `preview`
Infisical environment, and only the genuinely per-PR bits are injected here.

`supabase-auth` and `supabase-rest` need one extra step: they read
`POSTGRES_DB` via `valueFrom.secretKeyRef`, and an env entry may not carry both
`value` and `valueFrom`. The overlay uses a strategic-merge patch with
`valueFrom: null` to drop the secret reference — chosen over JSON6902 because
env lists merge on `name`, so no brittle array index is baked in.

## Known limitation: `NEXT_PUBLIC_*` is a build-time value

Next.js inlines `NEXT_PUBLIC_*` variables into the bundle during `next build`,
not at container start. The `NEXT_PUBLIC_API_URL` and
`NEXT_PUBLIC_SUPABASE_URL` entries this overlay injects therefore **only take
effect for values the app reads at runtime** — anything baked into the client
bundle still points wherever the image was built to point.

Two ways to close this, both in the app repo rather than here:

1. Pass the preview URLs as `--build-arg` when CI builds the PR image. CI knows
   the PR number, so it can compute `https://api-pr-<n>.preview.finaiance.com`.
2. Have the frontend read its API base from a runtime endpoint or a
   `window.__ENV__` bootstrap rather than from `NEXT_PUBLIC_*`.

Until one of those lands, treat **`agents-backend` previews as fully working
and `agents-ui` previews as partially wired**. The backend reads its config at
runtime, so it is unaffected.

## The provisioning hook

`provision-job.yml` is a `PreSync` hook, so it finishes before any pod that
needs the database starts. It clones `pr_<n>` from the frozen `preview_golden`
template — a file copy, about a second, versus a migration run.

It is **idempotent on purpose**: the clone is guarded by an existence check
rather than written as drop-and-recreate, because a hook re-runs on every
sync and a resync must not wipe a developer's test data. Only the Phase 6
reaper ever removes a preview database.

It takes `pg_advisory_lock(8145121)` — the same lock the nightly golden-template
build takes — so a preview created mid-swap cannot fail with *"source database
is being accessed by other users"*.

## ALB rule budget

Each preview adds **3 listener rules** (app, api, supabase) to the shared
`finaiance-public` group. Production uses 20 of the default 100, so the ceiling
is roughly 26 concurrent previews. With a 1-hour TTL you would expect ~5, so
this is comfortable — but it is a shared, finite budget, and exhausting it
shows up as a preview that silently will not route.

No `certificate-arn` annotation is set: with none, the AWS Load Balancer
Controller discovers the matching ACM cert from the hostnames, so the Phase 1
wildcard covers every preview without a Terraform change per PR.

**Open decision:** previews currently join production's ALB. Switching
`group.name` to `preview-public` in `ingress.yml` gives them their own load
balancer and full isolation for roughly $18/month.

## Cluster-scoped objects

None. Deliberately — every ClusterSecretStore from the bases is deleted here
and the ExternalSecrets are repointed at the fixed
`preview-*-secret-store` objects owned once by
`clusters/preview-shared/secret-stores/`. If a preview shipped its own, every
open PR would produce another Application claiming the same object.

The same reasoning removes the bases' `Namespace` objects: the ApplicationSet
sets `destination.namespace` and syncs with `CreateNamespace=true`.

## Lifecycle

Nothing in this directory manages its own lifetime. An Application exists for
exactly as long as its PR carries the `preview` label:

| | |
|---|---|
| **Created** | `.github/workflows/preview.yml` builds the image and adds the `preview` label. `k8s/argocd/preview-applicationset.yml` (pullRequest generator) sees it within ~60s and creates `preview-pr-<n>`. |
| **Expired** | `clusters/preview-shared/reaper` removes the label after 1 hour. The generator stops matching, ArgoCD deletes the Application, the namespace and every pod go with it. |
| **Regenerated** | Re-add the label — or re-run the workflow. Within 24h the database is still there, so it comes back in about a minute with its test data. |
| **Collected** | After 24h with no Application, the reaper drops `pr_<n>`. |

The reaper deletes no Kubernetes objects itself. It removes a GitHub label and
lets ArgoCD do the teardown, which is why there is no bespoke cleanup code
anywhere in this design.
