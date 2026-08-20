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

  # Two rules, evaluated in ascending rulePriority.
  #
  # ECR enforces two constraints that shape this: the `tagStatus = "any"` rule
  # must carry the HIGHEST priority number, and — the one that bit us — every
  # rule must have a UNIQUE set of tag prefixes. An earlier attempt used two
  # `pr-` rules (cap by count, then expire by age) and PutLifecyclePolicy
  # rejected it with "Rules must contain unique sets of tags per storage
  # class". Terraform cannot catch that; only the API validates the document.
  #
  # So preview images get exactly one rule, and it is age-based rather than
  # count-based: previews live an hour, so a 3-day window is generous, and
  # bounding by time means a burst of builds cannot leave stale images behind
  # the way a count cap can when a repository goes quiet.
  #
  # The catch-all rises 20 -> 30 because preview images now share these
  # repositories and would otherwise eat into production's retention. At
  # roughly $0.10/GB-month that is a couple of dollars; an evicted rollback
  # target costs considerably more.
  policy = jsonencode({
    rules = [
      {
        rulePriority = 1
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
        rulePriority = 2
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