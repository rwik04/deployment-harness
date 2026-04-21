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
    "modeler-service",
    "enterprise-retreival",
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