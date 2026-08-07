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

resource "aws_ecr_lifecycle_policy" "cleanup_policy" {
  for_each = var.services
  repository = aws_ecr_repository.service[each.value].name

  policy = jsonencode({
    rules = [
      {
        rulePriority = 1
        description  = "Keep only the last 10 images"
        selection = {
          tagStatus   = "any"
          countType   = "imageCountMoreThan"
          countNumber = 10
        }
        action = {
          type = "expire"
        }
      }
    ]
  })
}

output "ecr_repository_urls" {
  description = "Map of service name -> ECR repository URL"
  value = {
    for name, repo in aws_ecr_repository.service : name => repo.repository_url
  }
}