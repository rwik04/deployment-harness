# Original production cluster. Every value here reproduces the pre-split
# hardcoded literal EXACTLY — changing any of them can destroy/recreate live
# resources. Verify with a zero-diff `terraform plan` after any edit.

cluster_name = "finaiance-cluster"
name_prefix  = "finaiance"

vpc_cidr             = "10.0.0.0/16"
public_subnet_cidrs  = ["10.0.101.0/24", "10.0.102.0/24"]
private_subnet_cidrs = ["10.0.1.0/24", "10.0.2.0/24"]

node_role_name = "eks-nodegroup-role"

# EKS auto-upgraded this control plane to 1.36 out-of-band while both node
# groups stayed on 1.34. The variable default was still 1.34, so every plan
# proposed a downgrade — which AWS rejects, failing the whole apply. Pinned
# here to what is actually live.
#
# Node groups follow the cluster version, so applying this rolls both groups'
# AMIs. EKS supplies the capacity for that itself: the scale-up phase raises
# the Auto Scaling group's max and desired size PAST max_size (by up to twice
# the AZ count), and the default update strategy brings a replacement node to
# Ready before cordoning and draining the old one. Nothing needs pre-surging.
#
# What it does cost is downtime for every single-replica StatefulSet on the
# node being rolled, while its pod moves and its EBS volume detaches and
# reattaches — 18 PVC-bearing pods on on_demand_nodes, 3 on spot_nodes, none
# of them protected by a PodDisruptionBudget. Minutes each, not indefinite.
# Roll it in a watched window, one group at a time.
kubernetes_version = "1.36"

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
  # Per-PR preview environments. A single wildcard cert covers every
  # pr-<n>.preview.finaiance.com host, because preview hostnames are minted at
  # PR-open time and cannot be enumerated here the way every other bundle is.
  # Keep this bundle wildcard-ONLY: adding `preview.finaiance.com` as a SAN
  # makes ACM emit the same validation CNAME twice, and the for_each in
  # route53_records.aws_route53_record.alb_cert_validation keys on the domain,
  # so the duplicate would fail the apply with a duplicate-key error.
  preview = {
    primary = "*.preview.finaiance.com"
    sans    = []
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
  # Wildcard ALIAS: every preview host resolves to the same ALB, which then
  # routes by Host header using the per-PR ingress the ApplicationSet creates.
  "*.preview.finaiance.com",
]

create_alb_dns_records = true

# ESO + metrics-server were installed out-of-band and terraform-imported
# (2026-07-04). The values below reproduce each live release's user-supplied
# values EXACTLY — changing them upgrades the release on the live cluster.
manage_external_secrets = true
manage_metrics_server   = true

external_secrets_values = [
  <<-EOT
  installCRDs: true
  EOT
]

# Note: the odd arg list is verbatim what the live release was installed with
# (the address-types list was split across args); metrics-server works, so it
# is preserved as-is rather than corrected during import.
metrics_server_values = [
  <<-EOT
  args:
  - --kubelet-insecure-tls
  - --kubelet-preferred-address-types=InternalIP
  - Hostname
  - InternalDNS
  - ExternalDNS
  - ExternalIP
  EOT
]
