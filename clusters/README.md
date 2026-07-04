# Per-cluster GitOps overlays

`k8s/` remains the single source of truth for every service (manifests AND
image tags — CI keeps bumping `k8s/<svc>/kustomization.yml`, which flows to
all clusters). The original cluster's ArgoCD ApplicationSet globs `k8s/*`
directly and is untouched by this directory.

Each additional cluster gets `clusters/<name>/` with one thin overlay per
service, referencing `../../../k8s/<svc>` and patching only what differs per
cluster:

- Ingress `host`, `alb.ingress.kubernetes.io/group.name` (one ALB IngressGroup
  per cluster) and `certificate-arn` (per-cluster ACM certs; ARNs come from
  `terraform output -json alb_certificate_arns` in infra/cluster with that
  cluster's TF_DATA_DIR/tfvars).
- Every `ClusterSecretStore`'s `environmentSlug` (per-cluster Infisical
  environment on the SAME shared Infisical instance; create the env in each
  Infisical project and copy/adjust values — URL-bearing keys must point at
  the cluster's own hostnames).
- `argocd/`: the cluster's own ApplicationSet globbing `clusters/<name>/*`.
- `infisical-auth/`: namespace + sealed machine-identity secret only — extra
  clusters do NOT run the Infisical app, they consume the shared one.
- No `infisical/` overlay on purpose; exclude any other app a cluster should
  not run by simply not creating its overlay directory.

## Fresh-cluster supabase bootstrap gotchas (learned bringing up demo)

The original cluster's DB was restored from a dump, so a from-scratch initdb
had never run. On a fresh cluster expect ALL of these:

1. **PreSync hook deadlock**: the `supabase-db-migration` Job is an ArgoCD
   PreSync hook, but on first sync the configmaps/DB it needs don't exist yet
   (they're created by the main sync the hook blocks). Break it once with
   `kubectl apply --server-side -k clusters/<name>/supabase` (server-side is
   required — `postgres-app-schemas` exceeds client-side apply's annotation
   limit) and delete the stuck hook Job so ArgoCD retries.
2. **auth ownership**: init scripts create `auth` schema/functions owned by
   `postgres`/`supabase_admin`, but gotrue migrates as `supabase_auth_admin`:
   `ALTER SCHEMA auth OWNER TO supabase_auth_admin;` + same for functions
   `auth.uid()`, `auth.role()`, `auth.email()`.
3. **Missing schemas/extensions** (present on the original via the dump):
   `_supabase` db needs `CREATE SCHEMA _analytics; CREATE SCHEMA _supavisor;`
   (owner `supabase_admin`); `postgres` db needs `CREATE SCHEMA _realtime;`
   plus `CREATE EXTENSION supabase_vault CASCADE; CREATE EXTENSION timescaledb CASCADE;`.
4. **Kong routes the studio by hostname** — add the new cluster's studio host
   to `k8s/supabase/supabase-kong/volumes/api/kong.yml` (hosts are OR-matched,
   inert for other clusters) and `rollout restart` kong (configmap has
   `disableNameSuffixHash`, so no auto-roll).

## demo cluster

- `demo.finaiance.com` → agents-ui (subdomain apex); every other service at
  `<svc>.demo.finaiance.com`. Infisical environmentSlug: `demo` (argocd store
  stays on `prod` — token-only project).
- Bring-up order (after `infra/cluster` applies with envs/demo.tfvars):
  1. Restore the sealed-secrets master key into kube-system and restart the
     sealed-secrets controller (see k8s/infisical/SEALED_SECRETS.md).
  2. `kubectl apply -k clusters/demo/infisical-auth` and verify the
     `infisical-auth-secret` materializes in the infisical namespace.
  3. Create the `demo` env in each Infisical project and copy values.
  4. `kubectl apply -k clusters/demo/argocd` — everything else syncs from git.
