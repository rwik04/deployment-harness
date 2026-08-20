# `preview-shared` — the shared datastore tier for PR previews

One copy of each stateful dependency, in the `preview-shared` namespace, on the
`preview_nodes` spot node group. Every per-PR preview (Phase 4) points at these
and carries only its own app pods plus its own Supabase edge.

Nothing here is per-PR. Per-PR isolation happens *inside* these instances:

| Service | Per-PR unit |
|---|---|
| `supabase-db` (Postgres 15.8) | a database — `CREATE DATABASE pr_<repo>_<n> TEMPLATE preview_golden` |
| `clickhouse` | a database |
| `qdrant` / `typesense` | a collection name prefix |
| `minio` | a bucket |
| `redis` | a key prefix (numbered DBs cap at 16) |
| `memgraph` / `neo4j` | **none** — both Community, no multi-tenancy, so graph state is shared |
| `db-meridian` | shared; meridian-api needs a Postgres and a per-PR one would mean a PVC per preview |

## Why only `supabase-db`, and not the Supabase stack

The app schemas declare foreign keys into `auth.users` (see
`k8s/supabase/supabase-db/volumes/application_dbs/{04-dash,16-tasks,17-knowledge,18-connectors}.sql`)
and Postgres has no cross-database foreign keys. So each preview's `auth`
schema has to live inside that preview's own database, which means its own
GoTrue writing to it — and its own PostgREST and Kong alongside. Those are
per-PR, and they come from the Phase 4 overlay, not from here.

What this tier contributes is the Postgres *server* that holds every per-PR
database, plus the cluster-wide objects those databases need. Postgres roles
are cluster-scoped rather than per-database, so `supabase_admin`,
`authenticator`, `supabase_auth_admin` and the rest must exist on the server
before a cloned database is usable. That is why the wave-5
`supabase-db-migration` Job is kept while `supabase-app-migration` is dropped:
the latter blocks on `http://auth:9999/health`, which by design is not here.

## Deliberate deviations from the production bases

- **No `Namespace` objects.** Five bases each ship one, and the namespace
  transformer renames every one of them to `preview-shared` — which would
  leave five ArgoCD Applications fighting over a single cluster-scoped object.
  The ApplicationSet's `CreateNamespace=true` creates it instead.
- **`ClusterSecretStore`s are renamed** with a `preview-` prefix, for the same
  cluster-scoped reason, and repointed at the `staging` Infisical environment.
- **`wait-for-vector` is removed** from `supabase-db`. It hardcodes
  `vector.supabase.svc.cluster.local`, so from this namespace it would block on
  the *production* log shipper — a hidden dependency on prod for a preview to
  start.
- **ClickHouse's ingress is dropped.** Previews reach it over cluster DNS;
  keeping it out also spares the production ALB's finite rule budget.
- **RedisInsight is dropped** (browser UI, and previews are driven by tests),
  along with its otherwise-orphaned 2Gi PVC.
- **Volumes are test-sized**: 44Gi across the tier, against ~200Gi for the
  equivalent production volumes.

Footprint: **0.76 CPU / 3.6Gi of requests** across nine datastores, leaving
room for **3 concurrent previews** at 6.4Gi each on one `m7g.2xlarge`.

## `reaper/` — the TTL, and where the cost goes to zero

A CronJob every five minutes, doing three things:

1. **Compute TTL (1h)** — removes the `preview` label from PRs whose
   Application is over an hour old. It deletes nothing itself: ArgoCD's
   pullRequest generator stops matching an unlabelled PR and tears the
   Application down. Re-adding the label is the regenerate button.
2. **Data TTL (24h)** — drops `pr_<n>` databases whose Application is gone and
   whose creation stamp is over a day old. Age comes from a `COMMENT` the
   provisioning hook writes, because `pg_database` has no creation timestamp.
   A database with no stamp is kept rather than guessed at.
3. **Scale to zero** — when no preview is live and no golden-template build is
   running, sets the preview node group to `desiredSize 0`.

Point 3 is the whole cost story, and it takes this tier down with it — the
shared datastores ride on the same node. That is intentional: an idle day then
costs EBS alone, and the first request afterwards waits a few minutes for
Postgres and friends to come back. Cheaper than the ~$110/month keeping that
node warm 24/7 would cost.

Two design details worth not undoing:

- **The reaper has no preview `nodeSelector`.** It is the one preview workload
  that must run on a production node, because part of its job is bringing the
  preview node *back*.
- **"Keep the node up" is signalled by an active Job, not by Pending pods.**
  With the node at zero every pod in this namespace is Pending by design, so a
  Pending check would never scale down. The nightly golden build is therefore
  able to summon its own node, and `activeDeadlineSeconds` stops a wedged build
  from holding it open.

## Prerequisites before first sync

**Done.** The existing `staging` environment is used rather than a new
`preview` one — it was empty in all nine projects and nothing else reads it.
Each was populated from the environment that project's production store
currently reads (`dev` for most, `prod` for deep-research and knowledge), then
the preview-specific hosts were overridden. 326 secrets across nine projects:

| Project slug | Copied from | Used by |
|---|---|---|
| `supabase-vfg-j` | `dev` | `supabase-db`, and every preview's gotrue / postgrest / kong |
| `agents-backend-ii-fk` | `dev` | `qdrant`, `agents-backend` |
| `knowledge-w-s-ut` | `prod` | `typesense`, `knowledge` |
| `agents-frontend-i3-xq` | `dev` | `agents-ui` |
| `dash-xm3-h` | `dev` | `dash` |
| `flash-l-lfz` | `dev` | `flash` |
| `querier-o7b-c` | `dev` | `querier` |
| `deep-research-uih-o` | `prod` | `deep-research` |
| `meridian-4-agf` | `dev` | `meridian-api` |
| `knowledge-w-s-ut` | `prod` | also serves `memgraph` |

**`SMTP_HOST` on agents-backend was set to `smtp-disabled-in-preview`** — a
name that does not resolve, so preview mail fails closed. That was a deliberate
default rather than a lookup: left at its production value a preview would send
genuine email to real people. Change it if you want previews to exercise mail,
ideally against a catcher. Supabase's is `mail`, which already fails closed.

**Still pointing at production, by choice not oversight:** `LANGFUSE_HOST` /
`LANGFUSE_BASE_URL` in six projects, and the URLs for the seven services
previews do not run (toolbox, workspace, modeler, forecastor,
enterprise-retrieval, the OCR service, sandbox). Leaving them means previews
call production for those; replacing the namespace with a short name makes them
fail closed instead.

The `staging` environment's URL-bearing keys use **short service names**,
not the namespace-qualified FQDNs production uses. All eight services live in
one namespace per preview, so `http://dash-service:8006` resolves to *that*
preview, while production's `http://dash-service.dash.svc.cluster.local:8006`
would reach production from inside it:

| Key | Preview value |
|---|---|
| `DASH_SERVICE_URL` | `http://dash-service:8006` |
| `QUERIER_SERVICE_URL` | `http://querier-service:8001` |
| `FLASH_SERVICE_URL` | `http://flash-service:8007` |
| `DEEP_RESEARCH_SERVICE_URL` | `http://deep-research-service:8003` |
| `MERIDIAN_SERVICE_URL` | `http://meridian-api:8008` |
| datastore hosts | `<svc>.preview-shared.svc.cluster.local` |

Eleven further FQDNs are hardcoded in the deployments themselves rather than
coming from Infisical, and are redirected by `clusters/preview/kustomization.yml`
— see the note there. `knowledge` carries six of them, including the production
Postgres.

Four more, needed once before previews work end to end:

| What | Where | Why |
|---|---|---|
| `GITHUB_PREVIEW_TOKEN` in Infisical (project `argo-cd-mh2-b`, env `prod`) | a PAT with `repo` scope on the eight repositories | ExternalSecrets in `k8s/argocd` and `reaper/` materialise it into both namespaces — no `kubectl create secret`, nothing sensitive in git |
| ~~Annotate `preview-reaper` SA~~ | already correct in `reaper.yml` | the role name is deterministic (`preview-reaper-<cluster>`), so no output needs copying |
| ~~Set `role-to-assume` in the workflow~~ | already correct | same — `github-actions-preview` is a fixed name |
| Confirm the eight GitHub repo names | `k8s/argocd/preview-applicationset.yml` | the matrix `repo` values are as given; correct any that differ from the service name |
| Allow cross-repo workflow reuse | this repo → Settings → Actions → Access | the eight callers use the reusable workflow here; without it each fails on an opaque 404 |
| ~~Create a `preview` label per repo~~ | the workflow does it | `gh label create --force` runs before labelling, so a new repository needs no setup |

## `golden-template/` — the database previews are cloned from

A nightly CronJob rebuilds `preview_golden`, and Phase 4 creates each preview's
database with `CREATE DATABASE pr_<n> TEMPLATE preview_golden` — roughly a
second, because that is a file copy rather than a migration run.

Two findings about this Postgres server shaped how it has to be built, and both
rule out the approach you would reach for first:

1. **`template1` is bare** — `public` and `plpgsql`, nothing more. A plain
   `CREATE DATABASE` inherits no `auth` schema, no `extensions`, no `vault`.
   Since the app schemas carry foreign keys into `auth.users`, a preview
   database cannot be built from scratch by SQL alone.
2. **The initialised `postgres` database can never be a `TEMPLATE`.** Postgres
   refuses to clone a database with any session attached, and `postgres`
   permanently carries background workers: the pg_cron launcher
   (`cron.database_name = postgres`), the pg_net worker, and the TimescaleDB
   scheduler. Terminating them does not help — they reconnect.

The resolution is `datallowconn = false`, which is precisely how `template0`
stays permanently cloneable. With connections disallowed, no background worker
can attach and no human can wander in, so the database is always in a
consistent state to copy. Every build ends by freezing `preview_golden` that
way.

The job therefore runs as: dump the pristine structure out of `postgres` →
restore it into a fresh build database → let a **throwaway GoTrue sidecar**
migrate `auth` inside it (GoTrue owns those migrations and never exits, so it
cannot be a plain initContainer) → apply the numbered app schemas → verify →
freeze → swap.

`postgres` is treated as a read-only reference and is never migrated by this
job. That is what lets every build start from an identical base, which in turn
is what makes it safe to run the migrations with **`ON_ERROR_STOP=1`** — unlike
the in-cluster migration Jobs, which use `0` and merely warn. Tolerating errors
is reasonable when re-running against a live database; here it would bake a
subtly broken schema into every preview cloned that night, surfacing days later
as a confusing app bug instead of as a red CronJob.

**For Phase 4:** take `pg_advisory_lock(8145121)` around the per-PR clone. The
build takes the same lock, so a clone can never race the swap and fail with
*"source database is being accessed by other users"*.

## Bring-up

```sh
kubectl apply -k clusters/preview-shared/argocd   # once; everything else follows from git
```

The golden template does not exist until the CronJob has run at least once.
Trigger the first build by hand rather than waiting for 03:15:

```sh
kubectl create job -n preview-shared --from=cronjob/preview-golden-template golden-bootstrap
```

The node group must exist first (`infra/cluster/eks.tf`, `preview_nodes`) and
be scaled above zero, or every pod here stays Pending — which is the correct
behaviour, not a fault.

## Security note (pre-existing, not introduced here)

Two production bases carry credentials in plaintext in git, and this tier
inherits them rather than adding a second copy:

- `k8s/minio/secrets.yml` — `MINIO_ROOT_PASSWORD`
- `k8s/redis/config/redis.conf` — `requirepass`
- (also `k8s/clickhouse/config/langfuse-user.xml` — the `langfuse` user password)

Worth rotating into Infisical or sealed-secrets independently of this work.
