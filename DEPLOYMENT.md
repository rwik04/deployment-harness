# FinAIance Deployment Workflow

End-to-end documentation of how a code change in a service repository reaches the EKS cluster. This is the GitOps flow that all ECR-backed services in this repo use.

## High-Level Flow

```
┌─────────────────┐     ┌────────────┐     ┌─────────────┐     ┌──────────────────┐     ┌────────────┐     ┌─────────────┐
│ Service Repo    │ ──▶ │ GitHub     │ ──▶ │ Build &     │ ──▶ │ Push to ECR      │ ──▶ │ Commit to  │ ──▶ │ ArgoCD      │
│ (push to main)  │     │ Actions CI │     │ Tag image   │     │ (548772673111…)  │     │ finaiance- │     │ syncs EKS   │
│                 │     │            │     │ sha-<short> │     │                  │     │ iac        │     │ cluster     │
└─────────────────┘     └────────────┘     └─────────────┘     └──────────────────┘     └────────────┘     └─────────────┘
```

The pipeline has two GitHub Actions jobs in the service repo (`build-and-push` then `update-gitops-manifest`) followed by ArgoCD reconciliation triggered by the resulting commit on `finaiance-iac`.

## Repositories Involved

| Repo | Role |
| --- | --- |
| Service repos (`querier`, `Dash`, `Flash`, `agents_backend`, `agents_ui`, `modeler`, `sandbox`, `workspace`, `Forecastor-Agent`, `deep-research`, `enterprise_retreival`, `forecastor`, `toolbox`) | Source code + `Dockerfile` + `.github/workflows/aws-repository.yml`. Each push to `main` builds a Docker image and updates the GitOps manifest. |
| [`finaiance-iac`](https://github.com/FinAIance/finaiance-iac) | GitOps source of truth. Holds Terraform under [infra/](infra/) (provisions EKS, ECR, ArgoCD, ALB) and Kustomize manifests under [k8s/](k8s/). |
| AWS ECR (`548772673111.dkr.ecr.us-east-1.amazonaws.com`) | Image registry. One repository per service, defined in [infra/ecr_repository.tf](infra/ecr_repository.tf) iterating over [infra/variables.tf](infra/variables.tf). |
| AWS EKS (`finaiance-cluster`, `us-east-1`) | Kubernetes cluster, provisioned in [infra/eks.tf](infra/eks.tf). |
| ArgoCD (`argocd.finaiance.com`) | Installed via Helm in [infra/argocd.tf](infra/argocd.tf). The [k8s/argocd/applicationset.yml](k8s/argocd/applicationset.yml) `ApplicationSet` auto-generates one Argo `Application` per directory under `k8s/*`. |

## Step-by-Step

### 1. Developer pushes to `main` (service repo)

Each service ships a workflow named `Build, Push, and Update GitOps Manifest` at `.github/workflows/aws-repository.yml`. Reference: [querier/.github/workflows/aws-repository.yml](../querier/.github/workflows/aws-repository.yml).

Trigger:

```yaml
on:
  push:
    branches: ['main']
  workflow_dispatch:
```

The workflow's `env` block holds the per-service constants:

```yaml
env:
  AWS_REGION: us-east-1
  ECR_REPOSITORY: querier-service        # changes per repo
  ECR_REGISTRY: 548772673111.dkr.ecr.us-east-1.amazonaws.com
  GITOPS_REPO: FinAIance/finaiance-iac
  GITOPS_PATH: k8s/querier               # path under finaiance-iac
  KUSTOMIZE_IMAGE_NAME: querier-service  # logical name in deployment.yml
```

Per-repo mapping currently in production:

| Service repo | `ECR_REPOSITORY` | `GITOPS_PATH` | `KUSTOMIZE_IMAGE_NAME` |
| --- | --- | --- | --- |
| `querier` | `querier-service` | `k8s/querier` | `querier-service` |
| `Dash` | `dash-service` | `k8s/dash` | `dash-service` |
| `Flash` | `flash-service` | `k8s/flash` | `flash-service` |
| `agents_backend` | `agents-backend` | `k8s/agents-backend` | `agents-backend` |
| `agents_ui` | `agents-ui` | `k8s/agents-ui` | `agents-ui` |
| `modeler` | `modeler-service` | `k8s/modeler` | `modeler-service` |
| `sandbox` | `sandbox-service` | `k8s/sandbox` | `sandbox-service` |
| `workspace` | `workspace` | `k8s/workspace` | `workspace` |

### 2. Job `build-and-push` — build the image

Runs on `ubuntu-24.04-arm` (arm64 runner — the EKS node group uses Graviton `m7g.xlarge`, see [infra/eks.tf](infra/eks.tf)).

Steps:

1. **Checkout** the service repo at the pushed commit.
2. **Generate image tag** from the commit SHA:
   ```bash
   SHORT_SHA=$(git rev-parse --short=7 HEAD)
   echo "image_tag=sha-${SHORT_SHA}" >> "$GITHUB_OUTPUT"
   ```
   The tag format is always `sha-<7-char-hash>`.
3. **Configure AWS credentials** using `AWS_ACCESS_KEY_ID` / `AWS_SECRET_ACCESS_KEY` GitHub secrets in `us-east-1`.
4. **Login to ECR** via `aws-actions/amazon-ecr-login@v2`.
5. **Build, tag (twice — `sha-…` and `latest`), and push** to ECR:
   ```bash
   docker build \
     -t $ECR_REGISTRY/$ECR_REPOSITORY:$IMAGE_TAG \
     -t $ECR_REGISTRY/$ECR_REPOSITORY:latest \
     .
   docker push $ECR_REGISTRY/$ECR_REPOSITORY:$IMAGE_TAG
   docker push $ECR_REGISTRY/$ECR_REPOSITORY:latest
   ```

The image tag is exposed as an output so the next job can consume it.

### 3. Job `update-gitops-manifest` — bump the tag in `finaiance-iac`

Runs on `ubuntu-24.04`, depends on `build-and-push`.

Steps:

1. **Checkout `finaiance-iac`** into `gitops/` using `secrets.GITOPS_PAT` (a PAT with write access to the GitOps repo — `GITHUB_TOKEN` cannot push cross-repo).
2. **Install kustomize** v5.4.3.
3. **Edit the kustomization** at `gitops/$GITOPS_PATH`:
   ```bash
   kustomize edit set image \
     $KUSTOMIZE_IMAGE_NAME=$ECR_REGISTRY/$ECR_REPOSITORY:$IMAGE_TAG
   ```
   This rewrites the matching entry in the service's [k8s/<service>/kustomization.yml](k8s/) `images:` list. Example after a bump (see [k8s/querier/kustomization.yml](k8s/querier/kustomization.yml)):
   ```yaml
   images:
   - name: querier-service
     newName: 548772673111.dkr.ecr.us-east-1.amazonaws.com/querier-service
     newTag: sha-f0afe44
   ```
4. **Commit and push** to `main` of `finaiance-iac` as `github-actions[bot]`:
   ```
   chore(<service>): bump image to sha-<short>

   Source: <service-repo>@<full-sha>
   ```

The `deployment.yml` files reference only the short logical name (e.g. `image: querier-service:1.0.0` in [k8s/querier/deployment.yml:20](k8s/querier/deployment.yml#L20)). Kustomize's `images:` directive at apply time substitutes `name` → `newName:newTag`, so deployment manifests stay stable while only the kustomization commit changes. **Never hardcode the full ECR URL in `deployment.yml` for ECR-backed services.**

### 4. ArgoCD detects the commit and applies to EKS

ArgoCD is installed by Helm via [infra/argocd.tf](infra/argocd.tf) with its server exposed at `argocd.finaiance.com` through an ALB.

Inside the cluster, [k8s/argocd/applicationset.yml](k8s/argocd/applicationset.yml) creates one Argo `Application` per directory under `k8s/*`:

```yaml
generators:
  - git:
      repoURL: https://github.com/FinAIance/finaiance-iac
      revision: HEAD
      directories:
        - path: k8s/*

template:
  spec:
    project: default
    source:
      repoURL: https://github.com/FinAIance/finaiance-iac
      targetRevision: HEAD
      path: '{{.path.path}}'
    destination:
      server: https://kubernetes.default.svc
    syncPolicy:
      automated:
        prune: true
        selfHeal: true
      syncOptions:
        - CreateNamespace=true
        - ServerSideApply=true
        - RespectIgnoreDifferences=true
```

This means:

- A new directory under `k8s/` is automatically picked up as a new Application — no manual Argo wiring needed.
- `automated.prune: true` deletes resources that disappear from Git.
- `automated.selfHeal: true` reverts manual cluster edits back to the Git state.
- ArgoCD polls Git roughly every 3 minutes by default (or instantly via webhook if configured).

When ArgoCD sees the new commit on `finaiance-iac`, it:

1. Reads the updated `kustomization.yml`.
2. Renders the manifests with the new image tag.
3. Server-side applies the diff to the EKS cluster (`finaiance-cluster`).
4. The Deployment controller rolls pods with the new image, pulled from ECR by EKS nodes (which have `AmazonEC2ContainerRegistryReadOnly` via the node IAM role in [infra/iam.tf](infra/iam.tf)).

## Required Secrets / Permissions

Per-service-repo GitHub secrets:

| Secret | Used for |
| --- | --- |
| `AWS_ACCESS_KEY_ID` / `AWS_SECRET_ACCESS_KEY` | Push to ECR |
| `GITOPS_PAT` | Cross-repo write to `finaiance-iac` (the default `GITHUB_TOKEN` is scoped to the source repo) |

ECR repos are provisioned for the full service catalog in [infra/variables.tf](infra/variables.tf) — adding a new service requires appending its name to that list and running `terraform apply` before the workflow can push.

## Adding a New Service to This Flow

1. Add the ECR repository name to the `services` set in [infra/variables.tf](infra/variables.tf) and `terraform apply` from [infra/](infra/).
2. Create a new directory under [k8s/](k8s/) with `namespace.yml`, `deployment.yml`, `service.yml`, `secret-store.yml` (if needed), and `kustomization.yml`. The `deployment.yml` should reference the image by short name only (e.g. `image: my-service:1.0.0`); the `kustomization.yml` should declare the full ECR `newName` and a starting `newTag`. Mirror an existing directory like [k8s/querier/](k8s/querier/).
3. Commit to `main` of `finaiance-iac` — the `ApplicationSet` auto-creates the Argo `Application`.
4. In the service repo, copy `.github/workflows/aws-repository.yml` and update the four `env` values (`ECR_REPOSITORY`, `GITOPS_PATH`, `KUSTOMIZE_IMAGE_NAME`, plus the workflow's `name` if desired).
5. Make sure `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`, and `GITOPS_PAT` are configured as repo secrets.

## Notes / Gotchas

- **Non-ECR images** (postgres, redis, clickhouse, qdrant, neo4j, etc.) are pinned in their own `deployment.yml` and not managed by this flow — leave them alone.
- **`latest` tag** is also pushed but ArgoCD always reconciles to the SHA-tagged tag committed in `kustomization.yml`. `latest` is useful for ad-hoc `kubectl run` debugging only.
- **Rollback**: revert the `chore(<service>): bump image …` commit on `finaiance-iac` (or `kustomize edit set image` to a previous `sha-…` tag and commit). ArgoCD will roll the cluster back. No need to re-run the build.
- **CI gating**: the `aws-repository.yml` workflow runs independently of `ci.yml`. If you want CI to gate the deploy, add a `needs:` or `workflow_run` trigger — none of the current services do this.
- **Some repos still ship `deploy.yml`** with a legacy DigitalOcean droplet flow (e.g. [querier/.github/workflows/deploy.yml](../querier/.github/workflows/deploy.yml)). That path is unrelated to EKS and is being phased out in favor of this GitOps pipeline.
