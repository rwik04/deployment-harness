# locals {
#   cluster_tag_key   = "kubernetes.io/cluster/${module.eks.cluster_name}"
#   cluster_tag_value = "owned"
# }

# # IAM role assumed by AWS Data Lifecycle Manager to create/delete snapshots
# resource "aws_iam_role" "dlm_lifecycle" {
#   name = "dlm-lifecycle-role"

#   assume_role_policy = jsonencode({
#     Version = "2012-10-17"
#     Statement = [{
#       Effect    = "Allow"
#       Principal = { Service = "dlm.amazonaws.com" }
#       Action    = "sts:AssumeRole"
#     }]
#   })
# }

# resource "aws_iam_role_policy_attachment" "dlm_lifecycle" {
#   role       = aws_iam_role.dlm_lifecycle.name
#   policy_arn = "arn:aws:iam::aws:policy/service-role/AWSDataLifecycleManagerServiceRole"
# }

# # Bi-weekly snapshot policy for all PVC-backed EBS volumes in the cluster
# resource "aws_dlm_lifecycle_policy" "eks_ebs_snapshots" {
#   description        = "Bi-weekly snapshots for EKS EBS volumes - ${module.eks.cluster_name}"
#   execution_role_arn = aws_iam_role.dlm_lifecycle.arn
#   state              = "ENABLED"

#   policy_details {
#     resource_types = ["VOLUME"]

#     target_tags = {
#       (local.cluster_tag_key) = local.cluster_tag_value
#     }

#     schedule {
#       name = "biweekly-snapshot"

#       # Runs at 03:00 UTC on the 1st and 15th of every month.
#       create_rule {
#         cron_expression = "cron(0 3 1,15 * ? *)"
#       }

#       # Keep the last 4 snapshots per volume (~2 months of history)
#       retain_rule {
#         count = 4
#       }

#       tags_to_add = {
#         SnapshotCreatedBy = "DLM"
#         Cluster           = module.eks.cluster_name
#         Schedule          = "biweekly"
#       }

#       copy_tags = true
#     }
#   }

#   tags = {
#     Cluster = module.eks.cluster_name
#   }
# }
