# Creating a New Service on EKS

This guide walks through everything needed to onboard a new service into the FinAIance EKS cluster (`finaiance-cluster`, `us-east-1`). It is the practical companion to [DEPLOYMENT.md](DEPLOYMENT.md), which documents how an image flows through the full GitOps pipeline once a service exists.

## What "a service" means here

A service in this repo is a directory under [k8s/](k8s/) that contains the Kubernetes manifests for one workload. ArgoCD's [`ApplicationSet`](k8s/argocd/applicationset.yml) watches `k8s/*` and auto-creates an `Application` for every directory it finds — so creating a new directory under `k8s/` is what registers the service with the cluster. No manual ArgoCD wiring is needed.

## Prerequisites

Before you start, decide:

| Item | Example | Notes |
| --- | --- | --- |
| Service short name | `my-service` | Used as namespace, app label, kustomize image name. Stick to lowercase + hyphens. |
| ECR repository name | `my-service` | Must match the `KUSTOMIZE_IMAGE_NAME` in CI and the `name:` in `kustomization.yml` `images:`. |
| Container port | `8000` | What your app listens on inside the pod. |
| Public exposure? | yes / no | If yes, you'll add an ALB Ingress; if no, a `ClusterIP` Service is enough. |
| Health endpoint | `/health` | Used by liveness/readiness probes. |
| Secrets backend | Infisical project slug | Each service has its own Infisical project; you need the slug + `dev` env exists. |

## Steps at a glance

1. [Provision the ECR repository (Terraform)](#1-provision-the-ecr-repository-terraform)
2. [Create the manifest directory under `k8s/`](#2-create-the-manifest-directory-under-k8s)
3. [Write the manifests](#3-write-the-manifests)
4. [Wire up the GitHub Actions workflow in the service repo](#4-wire-up-the-github-actions-workflow-in-the-service-repo)
5. [Configure repo secrets](#5-configure-repo-secrets)
6. [Verify in ArgoCD and the cluster](#6-verify-in-argocd-and-the-cluster)

---

## 1. Provision the ECR repository (Terraform)

ECR repos are managed in [infra/ecr_repository.tf](infra/ecr_repository.tf) and iterate over the `services` set in [infra/variables.tf](infra/variables.tf).

Append your service's ECR repo name to that set:

```hcl
# infra/variables.tf
variable "services" {
  ...
  default = [
    "agents-ui",
    "agents-backend",
    ...
    "my-service",   # <-- add here
  ]
}
```

Then from [infra/](infra/):

```bash
cd infra
terraform plan
terraform apply
```

Apply must finish before the GitHub Actions workflow can push, because the workflow does `docker push 548772673111.dkr.ecr.us-east-1.amazonaws.com/my-service:...` and ECR will reject a push to a repository that doesn't exist.

The EKS node group already has `AmazonEC2ContainerRegistryReadOnly` (see [infra/iam.tf](infra/iam.tf)), so no extra IAM is needed for nodes to pull the new image.

## 2. Create the manifest directory under `k8s/`

```bash
mkdir k8s/my-service
```

Pick a reference service whose shape matches yours and copy from it:

| Reference | Use when… |
| --- | --- |
| [k8s/querier/](k8s/querier/) | Internal-only HTTP service, secrets via Infisical, scaled by HPA. |
| [k8s/agents-backend/](k8s/agents-backend/) | Internet-facing service exposed through the shared ALB Ingress (`finaiance-public`). |
| [k8s/dash/](k8s/dash/) | Minimal internal service without HPA. |

The name of the directory becomes the ArgoCD Application name (`{{.path.basename}}` in [k8s/argocd/applicationset.yml](k8s/argocd/applicationset.yml)).

## 3. Write the manifests

Below are the manifests every ECR-backed service needs, with examples for `my-service`. Adjust names, ports, and resources to your workload.

### 3.1 `namespace.yml`

One namespace per service. The service runs in its own namespace.

```yaml
# k8s/my-service/namespace.yml
apiVersion: v1
kind: Namespace
metadata:
  name: my-service
  labels:
    env: development
```

### 3.2 `deployment.yml`

Key points:

- **`image: my-service:1.0.0`** — short logical name only. The full ECR URL lives in `kustomization.yml`. **Never hardcode `548772673111.dkr.ecr.us-east-1.amazonaws.com/...` here for ECR-backed services.**
- **`topologySpreadConstraints`** spread pods across AZs — match the EKS node group's multi-AZ layout in [infra/eks.tf](infra/eks.tf).
- **`nodeAffinity`** prefers spot capacity, falls back to on-demand. Keep this — it's how cost stays low.
- **Liveness / readiness probes** must hit a real health endpoint or the pod will flap.
- **Resources** — set both `requests` (for scheduling) and `limits` (so one pod can't starve the node).

```yaml
# k8s/my-service/deployment.yml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: my-service
  namespace: my-service
  labels:
    app: my-service
spec:
  selector:
    matchLabels:
      app: my-service
  template:
    metadata:
      labels:
        app: my-service
    spec:
      terminationGracePeriodSeconds: 45
      topologySpreadConstraints:
        - maxSkew: 1
          topologyKey: topology.kubernetes.io/zone
          whenUnsatisfiable: DoNotSchedule
          labelSelector:
            matchLabels:
              app: my-service
      affinity:
        nodeAffinity:
          preferredDuringSchedulingIgnoredDuringExecution:
            - weight: 100
              preference:
                matchExpressions:
                  - key: capacity-type
                    operator: In
                    values: ["spot"]
            - weight: 50
              preference:
                matchExpressions:
                  - key: capacity-type
                    operator: In
                    values: ["on-demand"]
      containers:
        - name: my-service
          image: my-service:1.0.0
          imagePullPolicy: IfNotPresent
          ports:
            - containerPort: 8000
              name: http
          envFrom:
            - secretRef:
                name: my-service-secrets
          resources:
            requests:
              cpu: 250m
              memory: 800Mi
            limits:
              cpu: 500m
              memory: 1.5Gi
          livenessProbe:
            httpGet:
              path: /health
              port: 8000
            initialDelaySeconds: 30
            periodSeconds: 10
            timeoutSeconds: 5
            failureThreshold: 3
          readinessProbe:
            httpGet:
              path: /health
              port: 8000
            initialDelaySeconds: 30
            periodSeconds: 10
            timeoutSeconds: 5
```

> **Two ways to inject env vars.** `envFrom: secretRef` (used by `agents-backend`) pulls every key as an env var. `env: - valueFrom: secretKeyRef` (used by `querier`) declares each one explicitly. Pick one — explicit is safer if you only want a subset.

### 3.3 `service.yml`

`ClusterIP` is the right default. The Ingress (next section) is what makes it reachable from outside the cluster.

```yaml
# k8s/my-service/service.yml
apiVersion: v1
kind: Service
metadata:
  name: my-service-service
  namespace: my-service
spec:
  selector:
    app: my-service
  ports:
    - protocol: TCP
      port: 8000
      targetPort: 8000
      name: http
  type: ClusterIP
```

### 3.4 `secret-store.yml` (Infisical via External Secrets)

Two resources in one file:

1. A `ClusterSecretStore` that points at the service's Infisical project.
2. An `ExternalSecret` that materializes a regular `Secret` named `my-service-secrets` in the namespace.

The Deployment then reads `my-service-secrets` via `envFrom` or `secretKeyRef`. The External Secrets controller refreshes it every `refreshInterval`.

```yaml
# k8s/my-service/secret-store.yml
apiVersion: external-secrets.io/v1
kind: ClusterSecretStore
metadata:
  name: my-service-secret-store
  namespace: my-service
spec:
  provider:
    infisical:
      hostAPI: "https://infisical-aws.finaiance.com"
      auth:
        universalAuthCredentials:
          clientId:
            name: infisical-auth-secret
            key: clientId
            namespace: infisical
          clientSecret:
            name: infisical-auth-secret
            key: clientSecret
            namespace: infisical
      secretsScope:
        projectSlug: "my-service-xxxx"   # from Infisical UI
        environmentSlug: "dev"

---

apiVersion: external-secrets.io/v1
kind: ExternalSecret
metadata:
  name: my-service-external-secret
  namespace: my-service
spec:
  refreshInterval: 1h
  secretStoreRef:
    kind: ClusterSecretStore
    name: my-service-secret-store
  target:
    name: my-service-secrets
    creationPolicy: Owner
  data:
    - secretKey: DATABASE_URL
      remoteRef:
        key: DATABASE_URL
    - secretKey: OPENAI_API_KEY
      remoteRef:
        key: OPENAI_API_KEY
    # …add one entry per Infisical secret
```

The Infisical project + `dev` environment must exist before this manifest applies, otherwise `ExternalSecret` will sit in `SecretSyncedError`.

### 3.5 `hpa.yml` (optional)

Add only if the service should scale on CPU. Below mirrors the existing services.

```yaml
# k8s/my-service/hpa.yml
apiVersion: autoscaling/v2
kind: HorizontalPodAutoscaler
metadata:
  name: my-service
  namespace: my-service
spec:
  scaleTargetRef:
    apiVersion: apps/v1
    kind: Deployment
    name: my-service
  minReplicas: 2
  maxReplicas: 4
  metrics:
    - type: Resource
      resource:
        name: cpu
        target:
          type: Utilization
          averageUtilization: 75
  behavior:
    scaleDown:
      stabilizationWindowSeconds: 300
```

If you skip the HPA, set `spec.replicas` on the Deployment instead — otherwise you'll only get one pod.

### 3.6 `ingress-alb.yml` (only if internet-facing)

The cluster runs the AWS Load Balancer Controller (see [infra/alb_controller.tf](infra/alb_controller.tf)). All public services share one ALB via the `alb.ingress.kubernetes.io/group.name: finaiance-public` annotation; pick a unique `group.order` so listener rules stay deterministic. The ACM certificate ARN below is the wildcard for `*.finaiance.com`.

```yaml
# k8s/my-service/ingress-alb.yml
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: my-service-ingress-alb
  namespace: my-service
  annotations:
    alb.ingress.kubernetes.io/group.name: finaiance-public
    alb.ingress.kubernetes.io/group.order: "30"   # bump to a free number
    alb.ingress.kubernetes.io/scheme: internet-facing
    alb.ingress.kubernetes.io/target-type: ip
    alb.ingress.kubernetes.io/listen-ports: '[{"HTTP": 80}, {"HTTPS":443}]'
    alb.ingress.kubernetes.io/certificate-arn: arn:aws:acm:us-east-1:548772673111:certificate/f773ccae-2f6f-4c19-9abf-b2e5f1265086
    alb.ingress.kubernetes.io/ssl-redirect: "443"
spec:
  ingressClassName: alb
  rules:
    - host: my-service.finaiance.com
      http:
        paths:
          - path: /
            pathType: Prefix
            backend:
              service:
                name: my-service-service
                port:
                  number: 8000
```

Check existing Ingresses (e.g. [k8s/agents-backend/ingress-alb.yml](k8s/agents-backend/ingress-alb.yml)) for taken `group.order` values — use a number not already in use.

DNS for the chosen host (`my-service.finaiance.com`) needs a Route 53 record pointing at the shared ALB. That's a one-time setup outside this repo.

### 3.7 `kustomization.yml`

This file is what ArgoCD renders. It lists every manifest above and pins the ECR image tag.

```yaml
# k8s/my-service/kustomization.yml
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization

resources:
- namespace.yml
- secret-store.yml
- deployment.yml
- service.yml
- ingress-alb.yml   # only if you added it
- hpa.yml           # only if you added it

images:
- name: my-service
  newName: 548772673111.dkr.ecr.us-east-1.amazonaws.com/my-service
  newTag: sha-0000000   # placeholder; CI rewrites this on every push to main
```

The `name:` here must match the `image:` short name in `deployment.yml`. Kustomize substitutes `name` → `newName:newTag` at apply time.

## 4. Wire up the GitHub Actions workflow in the service repo

In your service's source repo, copy `.github/workflows/aws-repository.yml` from a sibling service (e.g. [`querier`](https://github.com/FinAIance/finaiance-iac)) and update the `env` block:

```yaml
env:
  AWS_REGION: us-east-1
  ECR_REPOSITORY: my-service                       # matches infra/variables.tf
  ECR_REGISTRY: 548772673111.dkr.ecr.us-east-1.amazonaws.com
  GITOPS_REPO: FinAIance/finaiance-iac
  GITOPS_PATH: k8s/my-service                      # the directory you created
  KUSTOMIZE_IMAGE_NAME: my-service                 # matches `name:` in kustomization.yml
```

The full pipeline (`build-and-push` → `update-gitops-manifest` → ArgoCD reconcile) is documented in [DEPLOYMENT.md](DEPLOYMENT.md#step-by-step). Don't reimplement it — just copy the file.

## 5. Configure repo secrets

The service repo needs three GitHub Actions secrets:

| Secret | Used for |
| --- | --- |
| `AWS_ACCESS_KEY_ID` | Push images to ECR. |
| `AWS_SECRET_ACCESS_KEY` | Push images to ECR. |
| `GITOPS_PAT` | Cross-repo write to `finaiance-iac` (default `GITHUB_TOKEN` is scoped to the source repo only). |

Same values as every other service — see your password manager / 1Password for the existing ones.

## 6. Verify in ArgoCD and the cluster

Once you've:

1. Run `terraform apply` (ECR exists),
2. Committed `k8s/my-service/*` to `main` of `finaiance-iac`,
3. Pushed once to `main` in the service repo (so CI builds and bumps `kustomization.yml`),

then within ~3 minutes ArgoCD should pick it up.

```bash
# Cluster pointer
aws eks update-kubeconfig --name finaiance-cluster --region us-east-1

# Argo CLI (or use https://argocd.finaiance.com)
argocd app list                        # expect: my-service
argocd app get my-service              # check sync + health
argocd app sync my-service             # force a sync if it hasn't picked up

# Raw kubectl
kubectl -n my-service get pods
kubectl -n my-service describe deploy my-service
kubectl -n my-service get externalsecret my-service-external-secret -o yaml
kubectl -n my-service logs deploy/my-service
```

Common first-deploy failures:

| Symptom | Likely cause |
| --- | --- |
| `ImagePullBackOff` | ECR repo missing (skipped step 1) or tag in `kustomization.yml` doesn't exist in ECR yet (CI hasn't run). |
| Pod stuck `CreateContainerConfigError` | `my-service-secrets` not yet materialized — check the `ExternalSecret` and Infisical project slug. |
| Argo Application missing | Directory empty or no `kustomization.yml`; the `ApplicationSet` only generates for directories under `k8s/*`. |
| Ingress 404 from the ALB | `group.order` collides, host has no Route 53 record, or `service.name`/`port` in the Ingress doesn't match `service.yml`. |

## Checklist

- [ ] Service name added to [infra/variables.tf](infra/variables.tf) and `terraform apply` run.
- [ ] `k8s/my-service/` directory created with `namespace.yml`, `deployment.yml`, `service.yml`, `secret-store.yml`, `kustomization.yml` (plus `hpa.yml` / `ingress-alb.yml` if applicable).
- [ ] `deployment.yml` uses the short image name (`image: my-service:1.0.0`), **not** the full ECR URL.
- [ ] `kustomization.yml` `images:` `name:` matches the short image name; `newName:` is the full ECR URL.
- [ ] Infisical project + `dev` environment exist with the keys listed in `secret-store.yml`.
- [ ] Service repo has `aws-repository.yml` workflow with the four `env` values updated.
- [ ] Service repo has `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`, `GITOPS_PAT` configured.
- [ ] First push to `main` triggers CI; resulting `chore(my-service): bump image …` commit appears on `finaiance-iac`.
- [ ] ArgoCD shows the `my-service` Application as `Synced` / `Healthy`.

## Related docs

- [DEPLOYMENT.md](DEPLOYMENT.md) — end-to-end CI/CD pipeline (image build → ECR → kustomize → ArgoCD).
- [k8s/argocd/applicationset.yml](k8s/argocd/applicationset.yml) — the generator that turns `k8s/*` directories into Argo Applications.
- [infra/eks.tf](infra/eks.tf), [infra/alb_controller.tf](infra/alb_controller.tf), [infra/argocd.tf](infra/argocd.tf) — cluster-level prerequisites that are already provisioned.
