variable "services" {
  description = "List of services that each get their own ECR repository"
  type        = set(string)

  default = [
    "agents-ui",
    "agents-backend",
    "querier-service",
    "deep-research",
    "toolbox-api-gateway",
    "toolbox-data-loader",
    "toolbox-finaiance-db",
    "toolbox-metadata-db",
    "toolbox-metadata-generator",
    "toolbox",
  ]
}