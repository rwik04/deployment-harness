# Original production cluster. Every value here reproduces the pre-split
# hardcoded literal EXACTLY — changing any of them can destroy/recreate live
# resources. Verify with a zero-diff `terraform plan` after any edit.

cluster_name = "finaiance-cluster"
name_prefix  = "finaiance"

vpc_cidr             = "10.0.0.0/16"
public_subnet_cidrs  = ["10.0.101.0/24", "10.0.102.0/24"]
private_subnet_cidrs = ["10.0.1.0/24", "10.0.2.0/24"]

node_role_name = "eks-nodegroup-role"

domain             = "finaiance.com"
route53_zone_id    = "Z08280801SDZ0R550DC28"
ingress_group_name = "finaiance-public"

alb_cert_groups = {
  app = {
    primary = "app.finaiance.com"
    sans    = []
  }
  api = {
    primary = "api.finaiance.com"
    sans    = []
  }
  clickhouse_infisical_workspace = {
    primary = "clickhouse.finaiance.com"
    sans    = ["infisical.finaiance.com", "workspace.finaiance.com"]
  }
  models = {
    primary = "models.finaiance.com"
    sans    = []
  }
  supa = {
    primary = "supa.finaiance.com"
    sans    = []
  }
  supabasestudio = {
    primary = "supabasestudio.finaiance.com"
    sans    = []
  }
  argocd = {
    primary = "argocd.finaiance.com"
    sans    = []
  }
  langfuse = {
    primary = "langfuse.finaiance.com"
    sans    = []
  }
  # Original cert was issued as `models-aws` + `monitoring`. Kept that
  # shape to preserve the ARN; the `models-aws` SAN is unused but its
  # validation CNAME stays in Route 53 so renewal succeeds.
  monitoring = {
    primary = "models-aws.finaiance.com"
    sans    = ["monitoring.finaiance.com"]
  }
  # Legacy `-aws` cert retained for Infisical (which stays on the `-aws`
  # hostname because every ESO ClusterSecretStore.hostAPI points there and
  # Infisical's own SITE_URL/HOST is set to `-aws`). The cert keeps its
  # original primary + SANs to preserve the ARN — `clickhouse-aws` and
  # `workspace-aws` are no longer routed to but their validation CNAMEs
  # remain in Route 53 so ACM auto-renewal still succeeds.
  infisical_aws = {
    primary = "clickhouse-aws.finaiance.com"
    sans    = ["infisical-aws.finaiance.com", "workspace-aws.finaiance.com"]
  }
}

alb_service_hosts = [
  "app.finaiance.com",
  "api.finaiance.com",
  "workspace.finaiance.com",
  "supa.finaiance.com",
  "supabasestudio.finaiance.com",
  "infisical.finaiance.com",
  "infisical-aws.finaiance.com",
  "clickhouse.finaiance.com",
  "models.finaiance.com",
  "argocd.finaiance.com",
  "monitoring.finaiance.com",
  "langfuse.finaiance.com",
]

create_alb_dns_records = true

# ESO + metrics-server exist on this cluster but were installed out-of-band.
# Flip to true only together with `terraform import` of the existing releases.
manage_external_secrets = false
manage_metrics_server   = false
