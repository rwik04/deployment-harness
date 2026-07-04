# IAM Role for the EKS cluster admin
resource "aws_iam_role" "eks_cluster_admin" {
    name = "eks-cluster-admin-role"
    assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Principal = {
          AWS = aws_iam_user.eks_cluster_admin_user.arn
        }
        Action = "sts:AssumeRole"
      }
    ]
  })
}

# admin policies
resource "aws_iam_role_policy_attachment" "eks_cluster_admin_AmazonEKSClusterPolicy" {
  role       = aws_iam_role.eks_cluster_admin.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonEKSClusterPolicy"
}

# IAM user for the EKS cluster admin
resource "aws_iam_user" "eks_cluster_admin_user" {
    name = "eks-cluster-admin-user"
}
resource "aws_iam_user_policy_attachment" "eks_cluster_admin_user_AmazonEKSClusterPolicy" {
    user = aws_iam_user.eks_cluster_admin_user.name
    policy_arn = "arn:aws:iam::aws:policy/IAMReadOnlyAccess"
}
