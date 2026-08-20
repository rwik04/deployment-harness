module "eks" {
  source  = "terraform-aws-modules/eks/aws"
  # Pinned exactly — see note in networking.tf.
  version = "21.17.0"

  name               = var.cluster_name
  kubernetes_version = var.kubernetes_version

  enable_irsa                              = true
  enable_cluster_creator_admin_permissions = true

  # Permission to get IP addresses from the VPC
  node_iam_role_additional_policies = {
    AmazonEKS_CNI_Policy = "arn:aws:iam::aws:policy/AmazonEKS_CNI_Policy"
  }

  vpc_id     = module.vpc.vpc_id
  subnet_ids = module.vpc.private_subnets

  endpoint_public_access  = true
  endpoint_private_access = true

  node_security_group_tags = {
    "kubernetes.io/cluster/${var.cluster_name}" = null
  }

  eks_managed_node_groups = {

    spot_nodes = {
      ami_type          = "AL2023_ARM_64_STANDARD"
      instance_types    = ["m7g.xlarge"]
      capacity_type     = "ON_DEMAND"
      iam_role_arn      = aws_iam_role.eks_nodes.arn
      max_pods_per_node = 110
      disk_size         = 100
      subnet_ids        = [module.vpc.private_subnets[0]] # azs[0]

      min_size     = 1
      max_size     = 1
      desired_size = 1
      labels = {
        compute_type    = "ec2"
        "capacity-type" = "on-demand"
      }

      attach_cluster_primary_security_group = true

      block_device_mappings = {
        xvda = {
          device_name = "/dev/xvda"
          ebs = {
            volume_size           = 100
            volume_type           = "gp3"
            iops                  = 3000
            throughput            = 150
            encrypted             = true
            delete_on_termination = true
          }
        }
      }
    }

    on_demand_nodes = {
      ami_type                       = "AL2023_ARM_64_STANDARD"
      instance_types                 = ["m7g.xlarge"]
      capacity_type       = "ON_DEMAND"
      iam_role_arn        = aws_iam_role.eks_nodes.arn
      max_pods_per_node   = 110
      disk_size           = 100
      subnet_ids          = [module.vpc.private_subnets[1]] # azs[1]

      min_size     = 1
      max_size     = 1
      desired_size = 1
      labels = {
        compute_type    = "ec2"
        "capacity-type" = "on-demand"
      }
      attach_cluster_primary_security_group = true

      block_device_mappings = {
        xvda = {
          device_name = "/dev/xvda"
          ebs = {
            volume_size           = 100
            volume_type           = "gp3"
            iops                  = 3000
            throughput            = 150
            encrypted             = true
            delete_on_termination = true
          }
        }
      }
    }

    # Per-PR preview environments (see clusters/preview/). Deliberately
    # different from the two groups above in three ways:
    #
    #   * SPOT — previews are disposable by construction, so an interruption
    #     costs a re-sync rather than data. Two interchangeable ARM types
    #     (both 8 vCPU / 32 GiB) so a shortage in one pool doesn't strand us.
    #   * min_size = 0 — the reaper scales this to 0 when no preview is live,
    #     which is where the cost actually goes to zero. The upstream module
    #     already sets `ignore_changes = [scaling_config[0].desired_size]`, so
    #     Terraform will not scale it back up behind the reaper's back.
    #   * tainted `env=preview:NoSchedule` — preview pods tolerate it, nothing
    #     else does. Production workloads can never land here, and preview
    #     workloads can never evict production off the other two nodes.
    #
    # Pinned to azs[0] like spot_nodes: gp3 is WaitForFirstConsumer, so the
    # shared preview tier's PVCs bind to whichever AZ the first node lands in
    # and are pinned there afterwards. A multi-AZ group would eventually scale
    # back up in the wrong AZ and leave those pods unschedulable.
    preview_nodes = {
      ami_type          = "AL2023_ARM_64_STANDARD"
      instance_types    = ["m7g.2xlarge", "m6g.2xlarge"]
      capacity_type     = "SPOT"
      iam_role_arn      = aws_iam_role.eks_nodes.arn
      max_pods_per_node = 110
      disk_size         = 100
      subnet_ids        = [module.vpc.private_subnets[0]] # azs[0]

      min_size     = 0
      max_size     = 2
      desired_size = 0

      labels = {
        compute_type    = "ec2"
        "capacity-type" = "spot"
        workload        = "preview"
      }

      taints = {
        preview = {
          key    = "env"
          value  = "preview"
          effect = "NO_SCHEDULE"
        }
      }

      attach_cluster_primary_security_group = true

      block_device_mappings = {
        xvda = {
          device_name = "/dev/xvda"
          ebs = {
            volume_size           = 100
            volume_type           = "gp3"
            iops                  = 3000
            throughput            = 150
            encrypted             = true
            delete_on_termination = true
          }
        }
      }
    }

    # gpu_nodes = {
    #   ami_type = "AL2023_x86_64_NVIDIA"
    #   instance_types = ["g6e.xlarge"]
    #   capacity_type = "ON_DEMAND"
    #   iam_role_arn      = aws_iam_role.eks_nodes.arn
    #   max_pods_per_node = 110
    #   disk_size         = 70
    #   subnet_ids        = [module.vpc.private_subnets[0]] # azs[0]

    #   min_size = 1
    #   max_size = 1
    #   desired_size = 1
    #   labels = {
    #     "workload-type" = "gpu-optimized"
    #     "nvidia.com/gpu" = "true"
    #   }
    #   attach_cluster_primary_security_group = true

    #   taints = {
    #     dedicated = {
    #       key = "dedicated"
    #       value = "gpu-workload"
    #       effect = "NO_SCHEDULE"
    #     }
    #   }

    #   block_device_mappings = {
    #     xvda = {
    #       device_name = "/dev/xvda"
    #       ebs = {
    #         volume_size           = 70
    #         volume_type           = "gp3"
    #         iops                  = 3000
    #         throughput            = 150
    #         encrypted             = true
    #         delete_on_termination = true
    #       }
    #     }
    #   }
    # }
  }

  addons = {
    vpc-cni = {
      before_compute = true
      configuration_values = jsonencode({
        env = {
          ENABLE_PREFIX_DELEGATION = "true"
          WARM_PREFIX_TARGET       = "1"
        }
      })
    }
    aws-ebs-csi-driver = {
      service_account_role_arn = module.ebs_csi_irsa_role.iam_role_arn
    }
    aws-efs-csi-driver = {
      service_account_role_arn = module.efs_csi_irsa_role.iam_role_arn
    }
    kube-proxy = {
    }
    coredns = {
    }
  }
}

module "ebs_csi_irsa_role" {
  source  = "terraform-aws-modules/iam/aws//modules/iam-role-for-service-accounts-eks"
  version = "5.60.0"

  role_name             = "ebs-csi-role-${module.eks.cluster_name}"
  attach_ebs_csi_policy = true

  oidc_providers = {
    main = {
      provider_arn               = module.eks.oidc_provider_arn
      namespace_service_accounts = ["kube-system:ebs-csi-controller-sa"]
    }
  }
}
