# Demo cluster — demo.finaiance.com serves agents-ui (subdomain apex),
# every other service at <svc>.demo.finaiance.com. Same Route53 zone as prod.

cluster_name = "demo-cluster"
name_prefix  = "demo"

vpc_cidr             = "10.1.0.0/16"
public_subnet_cidrs  = ["10.1.101.0/24", "10.1.102.0/24"]
private_subnet_cidrs = ["10.1.1.0/24", "10.1.2.0/24"]

node_role_name = "eks-nodegroup-role-demo"

domain             = "demo.finaiance.com"
route53_zone_id    = "Z08280801SDZ0R550DC28"
ingress_group_name = "demo-public"

alb_cert_groups = {
  # agents-ui lives at the subdomain apex
  app = {
    primary = "demo.finaiance.com"
    sans    = []
  }
  api = {
    primary = "api.demo.finaiance.com"
    sans    = []
  }
  # No infisical on demo (shared with the prod cluster) — this bundle only
  # carries clickhouse + workspace.
  clickhouse_workspace = {
    primary = "clickhouse.demo.finaiance.com"
    sans    = ["workspace.demo.finaiance.com"]
  }
  models = {
    primary = "models.demo.finaiance.com"
    sans    = []
  }
  supa = {
    primary = "supa.demo.finaiance.com"
    sans    = []
  }
  supabasestudio = {
    primary = "supabasestudio.demo.finaiance.com"
    sans    = []
  }
  argocd = {
    primary = "argocd.demo.finaiance.com"
    sans    = []
  }
  langfuse = {
    primary = "langfuse.demo.finaiance.com"
    sans    = []
  }
  monitoring = {
    primary = "monitoring.demo.finaiance.com"
    sans    = []
  }
}

alb_service_hosts = [
  "demo.finaiance.com",
  "api.demo.finaiance.com",
  "workspace.demo.finaiance.com",
  "supa.demo.finaiance.com",
  "supabasestudio.demo.finaiance.com",
  "clickhouse.demo.finaiance.com",
  "models.demo.finaiance.com",
  "argocd.demo.finaiance.com",
  "monitoring.demo.finaiance.com",
  "langfuse.demo.finaiance.com",
]

# Flip to true AFTER the first apply: the demo-public ALB only exists once the
# ALB controller reconciles the ArgoCD ingress created in that apply.
create_alb_dns_records = false

manage_external_secrets = true
manage_metrics_server   = true
