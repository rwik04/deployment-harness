variable "services" {
  description = "List of services that each get their own ECR repository"
  type        = set(string)

  default = [
    "agents-ui",
    "agents-backend",
    "querier-service",
    "deep-research",
    "dash-service",
    "flash-service",
    "forecastor-service",
    "forecastor-agent",
    "sandbox-service",
    "sandbox-executor",
    "modeler-service",
    "enterprise-retreival",
    "knowledge",
    "workspace",
    "toolbox-api-gateway",
    "toolbox-data-loader",
    "toolbox-metadata-generator",
    "toolbox",
    "models-ocr",
    "models-reranker",
    "models-stt",
    "meridian-api",
    "meridian-worker",
  ]
}

variable "static_site_domain_name" {
  description = "Primary domain served by the static-site CloudFront distribution."
  type        = string
  default     = "finaiance.com"
}

variable "static_site_subject_alternative_names" {
  description = "Extra names on the ACM cert / CloudFront aliases for the static site."
  type        = list(string)
  default     = ["www.finaiance.com"]
}

variable "static_site_bucket_name" {
  description = "Globally unique name for the S3 bucket holding the static site."
  type        = string
  default     = "finaiance-com-site"
}

variable "static_site_index_document" {
  description = "Default root object served at /."
  type        = string
  default     = "index.html"
}

variable "static_site_error_document" {
  description = "Page returned for 403/404 origin responses."
  type        = string
  default     = "index.html"
}

variable "static_site_price_class" {
  description = "CloudFront price class. PriceClass_100 = US/CA/EU only (cheapest)."
  type        = string
  default     = "PriceClass_100"
}

variable "github_preview_repositories" {
  description = "GitHub repositories whose pull_request workflows may assume the preview ECR-push role. Full org/repo, no wildcards — this is the only thing standing between a PR in any repo and push access to production image repositories. Casing must match the OIDC `sub` claim exactly: the org is lowercase `finaiance` and repository names keep their own casing (Dash, Flash)."
  type        = list(string)
  default = [
    "finaiance/agents_backend",
    "finaiance/agents_ui",
    "finaiance/Dash",
    "finaiance/Flash",
    "finaiance/querier",
    "finaiance/deep-research",
    "finaiance/knowledge",
    "finaiance/meridian",
  ]
}

variable "github_preview_services" {
  description = "ECR repositories the preview workflow is allowed to push to. Keep it to the services a preview actually runs."
  type        = list(string)
  default = [
    "agents-ui",
    "agents-backend",
    "dash-service",
    "flash-service",
    "querier-service",
    "deep-research",
    "knowledge",
    "meridian-api",
  ]
}
