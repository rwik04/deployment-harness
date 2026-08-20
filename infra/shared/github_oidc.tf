# GitHub Actions -> AWS via OIDC, for the preview-environment workflow
# (.github/workflows/preview.yml).
#
# Lives in infra/shared because it is account-level and its only job is pushing
# to the ECR repositories defined next door — nothing here is cluster-specific.
#
# OIDC rather than an access key on purpose: the workflow runs on every labelled
# PR, and a long-lived key with ECR push rights sitting in repository secrets is
# exactly the credential you do not want to rotate by hand.

data "aws_caller_identity" "current" {}

# GitHub's own OIDC issuer. Thumbprints are no longer verified by IAM for this
# provider, but the API still requires the field.
resource "aws_iam_openid_connect_provider" "github" {
  url             = "https://token.actions.githubusercontent.com"
  client_id_list  = ["sts.amazonaws.com"]
  thumbprint_list = ["6938fd4d98bab03faadb97b34396831e3780aea1"]

  tags = {
    ManagedBy = "terraform"
    Purpose   = "github-actions-preview"
  }
}

resource "aws_iam_role" "github_actions_preview" {
  name        = "github-actions-preview"
  description = "Push preview images to ECR from GitHub Actions."

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect    = "Allow"
        Principal = { Federated = aws_iam_openid_connect_provider.github.arn }
        Action    = "sts:AssumeRoleWithWebIdentity"
        Condition = {
          StringEquals = {
            "token.actions.githubusercontent.com:aud" = "sts.amazonaws.com"
          }
          # Scoped to pull_request runs in the named repositories only. A bare
          # `repo:ORG/*` here would let any workflow in any branch of any repo
          # assume this role — the standard way this pattern gets abused.
          StringLike = {
            "token.actions.githubusercontent.com:sub" = [
              for r in var.github_preview_repositories : "repo:${r}:pull_request"
            ]
          }
        }
      },
    ]
  })
}

# Push-only, and only to the repositories previews actually build. No delete:
# image lifecycle is the ECR policy's job, not CI's.
resource "aws_iam_role_policy" "github_actions_preview" {
  name = "ecr-push-preview"
  role = aws_iam_role.github_actions_preview.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "EcrAuth"
        Effect   = "Allow"
        Action   = ["ecr:GetAuthorizationToken"]
        Resource = "*"
      },
      {
        Sid    = "EcrPush"
        Effect = "Allow"
        Action = [
          "ecr:BatchCheckLayerAvailability",
          "ecr:CompleteLayerUpload",
          "ecr:InitiateLayerUpload",
          "ecr:PutImage",
          "ecr:UploadLayerPart",
        ]
        Resource = [
          for s in var.github_preview_services :
          "arn:aws:ecr:us-east-1:${data.aws_caller_identity.current.account_id}:repository/${s}"
        ]
      },
    ]
  })
}

output "github_actions_preview_role_arn" {
  description = "Set as `role-to-assume` in .github/workflows/preview.yml."
  value       = aws_iam_role.github_actions_preview.arn
}
