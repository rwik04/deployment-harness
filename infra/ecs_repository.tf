resource "aws_ecr_repository" "service" {
  for_each = var.services
  name                 = each.value
  image_tag_mutability = "MUTABLE"
  force_delete         = true

  image_scanning_configuration {
    scan_on_push = true
  }  

  tags = {
    Service = each.value
  }
}

output "ecr_repository_urls" {
  description = "Map of service name -> ECR repository URL"
  value = {
    for name, repo in aws_ecr_repository.service : name => repo.repository_url
  }
}