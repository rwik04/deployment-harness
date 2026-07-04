
resource "aws_efs_file_system" "meridian" {
  creation_token   = "${var.name_prefix}-meridian"
  encrypted        = true
  performance_mode = "generalPurpose"
  throughput_mode  = "bursting"

  lifecycle_policy {
    transition_to_ia = "AFTER_30_DAYS"
  }

  lifecycle_policy {
    transition_to_primary_storage_class = "AFTER_1_ACCESS"
  }

  tags = {
    Name = "${var.name_prefix}-meridian"
  }
}

resource "aws_security_group" "efs_meridian" {
  name        = "${var.name_prefix}-efs-meridian"
  description = "Allow NFS from EKS nodes to the meridian EFS file system"
  vpc_id      = module.vpc.vpc_id

  tags = {
    Name = "${var.name_prefix}-efs-meridian"
  }
}

resource "aws_vpc_security_group_ingress_rule" "efs_meridian_from_nodes" {
  security_group_id            = aws_security_group.efs_meridian.id
  description                  = "NFS from EKS nodes"
  from_port                    = 2049
  to_port                      = 2049
  ip_protocol                  = "tcp"
  referenced_security_group_id = module.eks.node_security_group_id
}

resource "aws_efs_mount_target" "meridian" {
  for_each = toset(module.vpc.private_subnets)

  file_system_id  = aws_efs_file_system.meridian.id
  subnet_id       = each.value
  security_groups = [aws_security_group.efs_meridian.id]
}

# IRSA for the aws-efs-csi-driver EKS addon (controller SA in kube-system).
module "efs_csi_irsa_role" {
  source  = "terraform-aws-modules/iam/aws//modules/iam-role-for-service-accounts-eks"
  version = "5.60.0"

  role_name             = "efs-csi-role-${module.eks.cluster_name}"
  attach_efs_csi_policy = true

  oidc_providers = {
    main = {
      provider_arn = module.eks.oidc_provider_arn
      namespace_service_accounts = [
        "kube-system:efs-csi-controller-sa",
        "kube-system:efs-csi-node-sa",
      ]
    }
  }
}

# MERIDIAN StorageClass for dynamic provisioning via EFS access points.
# The StorageClass name is intentionally NOT prefixed: k8s/meridian/api/pvc.yml
# references "efs-meridian" by name on every cluster.
resource "kubernetes_storage_class" "efs_meridian" {
  metadata {
    name = "efs-meridian"
  }

  storage_provisioner = "efs.csi.aws.com"
  reclaim_policy      = "Retain"
  volume_binding_mode = "Immediate"

  parameters = {
    provisioningMode      = "efs-ap"
    fileSystemId          = aws_efs_file_system.meridian.id
    directoryPerms        = "0755"
    gidRangeStart         = "1000"
    gidRangeEnd           = "2000"
    basePath              = "/meridian"
    subPathPattern        = "$${.PVC.namespace}/$${.PVC.name}"
    ensureUniqueDirectory = "true"
    reuseAccessPoint      = "false"
  }

  depends_on = [module.eks]
}

output "efs_meridian_id" {
  description = "EFS file system ID backing the efs-meridian StorageClass"
  value       = aws_efs_file_system.meridian.id
}
