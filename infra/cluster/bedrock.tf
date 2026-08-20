# IRSA role that lets selected app pods call AWS Bedrock (Claude via the
# Converse API) using ambient credentials — no static AWS keys, no per-user
# API keys. See BEDROCK_INTEGRATION_PLAN.md (repo root).
#
# Wiring after apply (NOT done by this file — GitOps side):
#   1. `terraform output bedrock_irsa_role_arn`
#   2. Annotate each service account in var.bedrock_namespace_service_accounts:
#        metadata.annotations["eks.amazonaws.com/role-arn"] = <that ARN>
#   3. Restart the pods so the pod-identity webhook injects the token.
# meridian's dynamically-spawned worker pods run under meridian:meridian-api
# (WORKER_SERVICE_ACCOUNT), so annotating that one SA covers api + workers.

data "aws_caller_identity" "current" {}

# Least-privilege: invoke Claude foundation models + the US cross-region
# inference profiles only. Widen the `anthropic.claude-*` globs if/when we add
# non-Claude Bedrock models (see plan D3 — Claude-only for now).
resource "aws_iam_policy" "bedrock_invoke" {
  name        = "bedrock-invoke-${module.eks.cluster_name}"
  description = "Invoke Bedrock Claude models (foundation models + US cross-region inference profiles)."

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "InvokeClaudeModels"
        Effect = "Allow"
        Action = [
          "bedrock:InvokeModel",
          "bedrock:InvokeModelWithResponseStream",
        ]
        Resource = [
          # Foundation models are region-scoped, account-less ARNs; a US
          # cross-region profile fans out to us-east-1/us-east-2/us-west-2, so
          # allow the model in any region.
          "arn:aws:bedrock:*::foundation-model/anthropic.claude-*",
          # The inference-profile object itself (account-scoped).
          "arn:aws:bedrock:*:${data.aws_caller_identity.current.account_id}:inference-profile/us.anthropic.claude-*",
        ]
      },
    ]
  })
}

module "bedrock_irsa_role" {
  source  = "terraform-aws-modules/iam/aws//modules/iam-role-for-service-accounts-eks"
  version = "5.60.0"

  role_name = "bedrock-invoke-${module.eks.cluster_name}"

  # Preview namespaces are minted per PR (preview-pr-1234), so the trust policy
  # cannot enumerate them. StringLike lets the `preview-*` entry in
  # var.bedrock_namespace_service_accounts match. The seven fixed entries carry
  # no wildcard, so StringLike evaluates identically to StringEquals for them.
  assume_role_condition_test = "StringLike"

  role_policy_arns = {
    bedrock = aws_iam_policy.bedrock_invoke.arn
  }

  oidc_providers = {
    main = {
      provider_arn               = module.eks.oidc_provider_arn
      namespace_service_accounts = var.bedrock_namespace_service_accounts
    }
  }
}

output "bedrock_irsa_role_arn" {
  description = "IRSA role ARN to annotate on Bedrock-invoking service accounts (eks.amazonaws.com/role-arn)."
  value       = module.bedrock_irsa_role.iam_role_arn
}
