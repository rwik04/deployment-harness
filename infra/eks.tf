module "eks" {
  source  = "terraform-aws-modules/eks/aws"
  version = "~> 21.0"

  name    = "finaiance-cluster"
  kubernetes_version = "1.34"

  enable_irsa = true
  enable_cluster_creator_admin_permissions = true
  
  # Permission to get IP addresses from the VPC
  node_iam_role_additional_policies = {
    AmazonEKS_CNI_Policy = "arn:aws:iam::aws:policy/AmazonEKS_CNI_Policy"
  }

  vpc_id     = module.vpc.vpc_id
  subnet_ids = module.vpc.private_subnets

  endpoint_public_access = true
  endpoint_private_access = true

  eks_managed_node_groups = {
    spot_nodes = {
      instance_types = ["t3.micro"]
      capacity_type  = "SPOT"
      iam_role_arn = aws_iam_role.eks_nodes.arn
      
      min_size     = 1
      max_size     = 1
      desired_size = 1
      labels = {
        compute_type = "ec2"
      }

      attach_cluster_primary_security_group = true
    }

    on_demand_nodes = {
      instance_types = ["t3.micro"]
      capacity_type  = "ON_DEMAND"
      iam_role_arn = aws_iam_role.eks_nodes.arn

      min_size     = 1
      max_size     = 1
      desired_size = 1
      labels = {
        compute_type = "ec2"
      }
      attach_cluster_primary_security_group = true
    }
  }

  addons = {
    vpc-cni = {
        most_recent = true
        before_compute = true
    }
    kube-proxy = {
        most_recent = true
    }
    coredns = {
        most_recent = true
    }
  }
}
