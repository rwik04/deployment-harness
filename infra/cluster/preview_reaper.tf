# IRSA role for the preview reaper (clusters/preview-shared/reaper).
#
# The reaper is what turns "previews are cheap" into "previews are nearly free":
# when no preview is live and no golden-template build is running, it sets the
# preview node group to desiredSize 0 and the compute bill stops. It scales the
# group back to 1 the moment either reappears.
#
# Scoped to this cluster's node groups only — the reaper must never be able to
# resize the production groups, which is the one mistake here that would take
# the platform down rather than just cost money.
resource "aws_iam_policy" "preview_reaper" {
  name        = "preview-reaper-${module.eks.cluster_name}"
  description = "Scale the preview node group to and from zero."

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "ReadNodegroups"
        Effect   = "Allow"
        Action   = ["eks:ListNodegroups", "eks:DescribeNodegroup"]
        Resource = [
          "arn:aws:eks:*:${data.aws_caller_identity.current.account_id}:cluster/${module.eks.cluster_name}",
          "arn:aws:eks:*:${data.aws_caller_identity.current.account_id}:nodegroup/${module.eks.cluster_name}/*/*",
        ]
      },
      {
        Sid    = "ScalePreviewNodegroupOnly"
        Effect = "Allow"
        Action = ["eks:UpdateNodegroupConfig"]
        # The wildcard covers the module's generated suffix
        # (preview_nodes-20260819...) while still excluding spot_nodes and
        # on_demand_nodes by name.
        Resource = [
          "arn:aws:eks:*:${data.aws_caller_identity.current.account_id}:nodegroup/${module.eks.cluster_name}/preview_nodes*/*",
        ]
      },
    ]
  })
}

module "preview_reaper_irsa_role" {
  source  = "terraform-aws-modules/iam/aws//modules/iam-role-for-service-accounts-eks"
  version = "5.60.0"

  role_name = "preview-reaper-${module.eks.cluster_name}"

  role_policy_arns = {
    reaper = aws_iam_policy.preview_reaper.arn
  }

  oidc_providers = {
    main = {
      provider_arn               = module.eks.oidc_provider_arn
      namespace_service_accounts = ["preview-shared:preview-reaper"]
    }
  }
}

output "preview_reaper_irsa_role_arn" {
  description = "Annotate the preview-reaper ServiceAccount with this (eks.amazonaws.com/role-arn)."
  value       = module.preview_reaper_irsa_role.iam_role_arn
}
