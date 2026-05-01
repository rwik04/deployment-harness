# Infisical Bootstrap Secrets — Sealed Secrets Runbook

The Infisical instance at `infisical-aws.finaiance.com` is the secret manager for
every other app in this cluster, but its own bootstrap configuration cannot live
inside Infisical (chicken-and-egg). Instead, the two `Secret`s in this
directory are committed in **encrypted** form using
[Bitnami Sealed Secrets](https://github.com/bitnami-labs/sealed-secrets):

| File in git (encrypted) | Materialised `Secret` | Consumed by |
| --- | --- | --- |
| `infisical-secrets.sealed.yml` | `infisical-secrets` | `backend/deployment.yml`, `postgres/statefulset.yml` |
| `auth-secret.sealed.yml` | `infisical-auth-secret` | every other app's `ClusterSecretStore` (ESO Machine Identity) |

The encryption key lives only inside the cluster (`kube-system` namespace).
GitHub, your laptop, and CI **cannot** decrypt these files. Only the
`sealed-secrets-controller` Pod can — and it does so in memory, then writes a
regular `Secret` of the same name+namespace which Pods mount as usual.

---

## One-time setup (already done if `terraform apply` from `infra/` has run)

The controller is installed by [`infra/sealed_secrets.tf`](../../infra/sealed_secrets.tf).
After the very first `terraform apply` that creates it, **back up the master
key immediately** — without it you cannot decrypt anything in this directory if
the cluster is ever lost:

```bash
kubectl get secret -n kube-system \
  -l sealedsecrets.bitnami.com/sealed-secrets-key \
  -o yaml > sealed-secrets-master.key

# Store sealed-secrets-master.key in 1Password (vault: "FinAIance / Infrastructure",
# item name "EKS sealed-secrets master key"). DO NOT commit it — .gitignore
# already blocks *.master.key, but double-check with `git status`.
```

Install the `kubeseal` CLI on every machine that needs to author or rotate
these secrets:

```bash
brew install kubeseal     # macOS
# or download from https://github.com/bitnami-labs/sealed-secrets/releases
```

Make sure your `kubectl` context points at `finaiance-cluster` before running
any `kubeseal` command — it fetches the controller's public key over the
current kube-context.

```bash
aws eks update-kubeconfig --region us-east-1 --name finaiance-cluster
kubectl config current-context     # should end with /finaiance-cluster
```

---

## Authoring or rotating a secret

The flow is always the same:

1. Edit a **plaintext copy** that lives outside git (the `.plain.yml` suffix is
   covered by `.gitignore`).
2. `kubeseal` it into the `*.sealed.yml` that gets committed.
3. Commit the sealed file. ArgoCD syncs, the controller decrypts, the materialised
   `Secret` rolls forward, the consuming Deployment/StatefulSet picks it up.

### `infisical-secrets`

```bash
# 1. Open the local plaintext working copy (gitignored). Keep it under
#    ~/secrets-vault/finaiance/ or anywhere outside the repo — never inside it.
mkdir -p ~/secrets-vault/finaiance
$EDITOR ~/secrets-vault/finaiance/infisical-secrets.plain.yml

# 2. Seal it into the file Argo will apply.
kubeseal \
  --controller-namespace kube-system \
  --controller-name sealed-secrets-controller \
  --format yaml \
  < ~/secrets-vault/finaiance/infisical-secrets.plain.yml \
  > k8s/infisical/infisical-secrets.sealed.yml

# 3. Verify the output is pure ciphertext (no recognisable values) before committing.
grep -E 'ENCRYPTION_KEY|AUTH_SECRET|POSTGRES_PASSWORD' \
  k8s/infisical/infisical-secrets.sealed.yml
# You should see lines like `ENCRYPTION_KEY: AgBu...` (base64 ciphertext), never plaintext.

git add k8s/infisical/infisical-secrets.sealed.yml
git commit -m "chore(infisical): rotate bootstrap secrets"
git push
```

### `infisical-auth-secret`

Same recipe with the other file pair:

```bash
$EDITOR ~/secrets-vault/finaiance/auth-secret.plain.yml

kubeseal \
  --controller-namespace kube-system \
  --controller-name sealed-secrets-controller \
  --format yaml \
  < ~/secrets-vault/finaiance/auth-secret.plain.yml \
  > k8s/infisical/auth-secret.sealed.yml
```

### Updating one key without re-sealing the whole file

Useful when you only rotate `AUTH_SECRET` and don't want a noisy diff on every
ciphertext blob:

```bash
echo -n "<new-value>" | kubectl create secret generic infisical-secrets \
  --namespace infisical \
  --dry-run=client \
  --from-file=AUTH_SECRET=/dev/stdin \
  -o yaml \
| kubeseal \
    --controller-namespace kube-system \
    --controller-name sealed-secrets-controller \
    --format yaml \
    --merge-into k8s/infisical/infisical-secrets.sealed.yml
```

---

## Verifying after deploy

```bash
# The SealedSecret CR (encrypted, fine to share)
kubectl get sealedsecret -n infisical

# The materialised Secret (decrypted, treat as sensitive)
kubectl get secret infisical-secrets -n infisical -o yaml

# Status should show "Successfully unsealed" in the controller logs
kubectl logs -n kube-system deploy/sealed-secrets-controller --tail=50 \
  | grep -i infisical
```

If a `SealedSecret` shows `Status.Conditions[].Reason: Unsealing failed`, the
most common cause is that the file was sealed against a different cluster's
controller, or the `metadata.namespace` / `metadata.name` was changed after
sealing (the namespace+name is bound into the ciphertext by design).

---

## Disaster recovery

If the cluster is destroyed and recreated, the new sealed-secrets controller
will mint a brand new keypair and **cannot** decrypt the existing
`*.sealed.yml` files. To restore:

```bash
# 1. Re-create the cluster (terraform apply from infra/).
# 2. Restore the master key BEFORE letting the controller mint a new one:
kubectl apply -f sealed-secrets-master.key   # the file from 1Password
# 3. Restart the controller so it picks up the restored key:
kubectl rollout restart deployment sealed-secrets-controller -n kube-system
# 4. ArgoCD will then sync k8s/infisical/ and the existing sealed files
#    will decrypt as before — no need to re-seal or rotate.
```

If the master key is also lost, the `*.sealed.yml` files in git are unrecoverable
and every value inside them must be regenerated and re-sealed from scratch
(rotate at the source: GitHub App private key, Postgres password, Redis password,
Infisical Machine Identity, etc.).

---

## Why these two files specifically (and not every secret in the cluster)

Every other app in `k8s/*` already pulls its secrets from Infisical via
External Secrets Operator (`secret-store.yml` files). Sealed Secrets is used
*only* for the bootstrap layer that has to exist before Infisical does.
When adding a new app, do **not** seal its secrets — push them to Infisical
and hydrate via an `ExternalSecret` like every other service.
