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

  # Three rules, evaluated in ascending rulePriority. ECR requires the
  # `tagStatus = "any"` rule to carry the HIGHEST priority number, so the
  # catch-all stays last.
  #
  # Preview builds (clusters/preview/) push one image per PR revision into
  # these same repositories. Under the previous single "keep last 20, any tag"
  # rule a busy week of PRs would silently evict production tags — the first
  # symptom being an ImagePullBackOff on a rollback. Rules 1 and 2 give
  # preview images their own bounded budget so they can never do that.
  policy = jsonencode({
    rules = [
      {
        rulePriority = 1
        description  = "Cap preview images at 10 per repository"
        selection = {
          tagStatus     = "tagged"
          tagPrefixList = ["pr-"]
          countType     = "imageCountMoreThan"
          countNumber   = 10
        }
        action = {
          type = "expire"
        }
      },
      {
        rulePriority = 2
        description  = "Expire preview images after 3 days"
        selection = {
          tagStatus     = "tagged"
          tagPrefixList = ["pr-"]
          countType     = "sinceImagePushed"
          countUnit     = "days"
          countNumber   = 3
        }
        action = {
          type = "expire"
        }
      },
      {
        # Raised 20 -> 30 so production still retains ~20 images once preview
        # tags are sharing the repository. Storage is $0.10/GB-month; an
        # unintended eviction of a rollback target is considerably dearer.
        rulePriority = 3
        description  = "Keep only the last 30 images (catch-all)"
        selection = {
          tagStatus   = "any"
          countType   = "imageCountMoreThan"
          countNumber = 30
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