# Per-cluster Terraform root

This root module is applied **once per cluster**. Each cluster has:

- a tfvars file in `envs/` (all cluster-specific values),
- a backend config in `backends/` (its own S3 state key),
- its own Terraform data dir (`TF_DATA_DIR`) so both clusters can stay
  initialized side by side and a stale `.terraform/` can never apply to the
  wrong cluster.

Account-level resources (ECR, static site, Route53 zone, admin IAM) live in
`../shared` — never duplicate them here.

## Commands

The S3 backend in Terraform 1.5.x cannot read the `aws login` credential
cache, so run terraform through the `terraform` profile in ~/.aws/config
(its credential_process re-exports the login session and self-refreshes,
which long applies need — a one-shot `eval $(aws configure
export-credentials --format env)` expires mid-apply on EKS creation):

```sh
export AWS_PROFILE=terraform AWS_SDK_LOAD_CONFIG=1
```

Always pair the same env's `TF_DATA_DIR`, backend config, and tfvars:

```sh
# Original production cluster
TF_DATA_DIR=.terraform.finaiance terraform init -backend-config=backends/finaiance.s3.tfbackend
TF_DATA_DIR=.terraform.finaiance terraform plan  -var-file=envs/finaiance.tfvars
TF_DATA_DIR=.terraform.finaiance terraform apply -var-file=envs/finaiance.tfvars

# Demo cluster
TF_DATA_DIR=.terraform.demo terraform init -backend-config=backends/demo.s3.tfbackend
TF_DATA_DIR=.terraform.demo terraform plan  -var-file=envs/demo.tfvars
TF_DATA_DIR=.terraform.demo terraform apply -var-file=envs/demo.tfvars
```

Never run `terraform init -upgrade` casually — both roots pin providers via
`.terraform.lock.hcl`, and provider drift shows up as phantom plan diffs.

## Bringing up a NEW cluster

1. Copy an `envs/*.tfvars` + `backends/*.s3.tfbackend` pair; change every
   name/CIDR/hostname (IAM role names and EKS cluster names are account-global;
   the ingress group name must be unique or DNS record lookup multi-matches).
2. First apply the VPC alone: `terraform apply -target=module.vpc ...`.
   (aws_efs_mount_target keys on subnet IDs, which are unknown until the VPC
   exists; existing clusters are unaffected — their subnets are in state.)
3. Apply with `create_alb_dns_records = false` — the ALB doesn't exist until
   the ALB controller (installed by this apply) reconciles the ArgoCD ingress.
4. Flip `create_alb_dns_records = true`, apply again → Route53 alias records.
5. Continue with the GitOps bootstrap (sealed-secrets master key restore,
   `clusters/<name>/` overlays, ArgoCD ApplicationSet) — see `clusters/README`
   and DEPLOYMENT.md.

## Cardinal rules

- `envs/finaiance.tfvars` reproduces the pre-split literals **exactly**;
  `terraform plan` for it must always be a no-op unless you intend a change.
- Never rename `alb_cert_groups` keys or edit `alb_service_hosts` entries for
  a live cluster without checking the plan — they are for_each keys in state.
- ESO and metrics-server on the original cluster predate Terraform management:
  `manage_external_secrets` / `manage_metrics_server` stay `false` there until
  the existing helm releases are `terraform import`ed.
