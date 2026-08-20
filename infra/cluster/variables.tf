# Per-cluster interface. This root is applied once per cluster with its own
# tfvars file (envs/*.tfvars) and its own S3 state key (backends/*.s3.tfbackend).
# GOLDEN RULE: envs/finaiance.tfvars must reproduce the pre-split literals
# exactly so `terraform plan` stays a no-op for the live cluster.

variable "cluster_name" {
  description = "EKS cluster name (unique per account+region)."
  type        = string
}

variable "name_prefix" {
  description = "Prefix for cluster-scoped AWS resource names/tags: VPC, EFS creation token + SG, S3 gateway tag, cert tags."
  type        = string
}

variable "kubernetes_version" {
  description = "EKS Kubernetes version. Must be >= the live control plane's version for every cluster using it — EKS has no downgrade path, so a lower value fails the apply rather than changing anything."
  type        = string
  default     = "1.36"
}

variable "vpc_cidr" {
  description = "VPC CIDR. Must be unique across clusters if they are ever peered."
  type        = string
}

variable "public_subnet_cidrs" {
  type = list(string)
}

variable "private_subnet_cidrs" {
  type = list(string)
}

variable "azs" {
  description = "Availability zones; node groups pin to [0] (spot) and [1] (on-demand)."
  type        = list(string)
  default     = ["us-east-1a", "us-east-1b"]
}

variable "node_role_name" {
  description = "Name for the node-group IAM role. IAM role names are account-global, so this must differ per cluster."
  type        = string
}

variable "domain" {
  description = "Base domain for this cluster's ingress hostnames (argocd.<domain>, monitoring.<domain>, ...)."
  type        = string
}

variable "route53_zone_id" {
  description = "Hosted zone that receives this cluster's ALB alias + ACM validation records (owned by infra/shared)."
  type        = string
}

variable "ingress_group_name" {
  description = "ALB IngressGroup name. Must be unique per cluster: the controller tags the ALB with ingress.k8s.aws/stack=<this>, and route53_records.tf discovers the ALB by that tag."
  type        = string
}

variable "alb_cert_groups" {
  description = "ACM certificate bundles terminated at this cluster's ALB, keyed by stable bundle name. Keys are for_each keys in state — never rename a key for a live cluster (it replaces the cert)."
  type = map(object({
    primary = string
    sans    = list(string)
  }))

  validation {
    condition     = contains(keys(var.alb_cert_groups), "argocd") && contains(keys(var.alb_cert_groups), "monitoring")
    error_message = "alb_cert_groups must contain 'argocd' and 'monitoring' keys — their cert ARNs are referenced by the ArgoCD and Grafana helm ingresses."
  }
}

variable "alb_service_hosts" {
  description = "Full hostnames aliased to this cluster's ALB. Values are for_each keys in state — use complete FQDNs."
  type        = set(string)
}

variable "create_alb_dns_records" {
  description = "The ALB only exists after the ALB controller reconciles the first ingress (installed in the same apply). Bring a new cluster up with false, then flip to true for a second apply."
  type        = bool
  default     = true
}

variable "manage_external_secrets" {
  description = "Install External Secrets Operator via this stack. false for the original cluster until its out-of-band helm release is terraform-imported."
  type        = bool
  default     = false
}

variable "external_secrets_chart_version" {
  description = "external-secrets chart version (cluster A runs 2.2.0, installed out-of-band)."
  type        = string
  default     = "2.2.0"
}

variable "external_secrets_values" {
  description = "Raw helm values documents for external-secrets. Must match the live release's user-supplied values exactly for an imported release to plan as a no-op."
  type        = list(string)
  default     = []
}

variable "manage_metrics_server" {
  description = "Install metrics-server via this stack (HPAs depend on it). false for the original cluster until its out-of-band helm release is terraform-imported."
  type        = bool
  default     = false
}

variable "metrics_server_chart_version" {
  description = "metrics-server chart version (cluster A runs 3.13.0, installed out-of-band)."
  type        = string
  default     = "3.13.0"
}

variable "metrics_server_values" {
  description = "Raw helm values documents for metrics-server. Must match the live release's user-supplied values exactly for an imported release to plan as a no-op."
  type        = list(string)
  default     = []
}

variable "bedrock_namespace_service_accounts" {
  description = "Kubernetes <namespace>:<serviceaccount> pairs allowed to assume the Bedrock IRSA role (bedrock.tf). Each listed SA must be annotated with eks.amazonaws.com/role-arn = <bedrock_irsa_role_arn> and its pods restarted. meridian workers run under meridian:meridian-api (WORKER_SERVICE_ACCOUNT)."
  type        = list(string)
  default = [
    "agents-backend:bedrock-invoker", # Phase 1: document/spreadsheet agent (in-process LLM calls)
    "meridian:meridian-api",          # meridian-api + its dynamically-spawned worker pods
    # Phase 2 microservices — dedicated bedrock-invoker SA per namespace:
    "deep-research:bedrock-invoker",
    "querier:bedrock-invoker",
    "dash:bedrock-invoker",
    "forecastor:bedrock-invoker",
    "modeler:bedrock-invoker",
    # Per-PR preview namespaces (clusters/preview/). Wildcard — requires
    # assume_role_condition_test = "StringLike" in bedrock.tf.
    "preview-*:bedrock-invoker",
  ]
}
