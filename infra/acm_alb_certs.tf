# ACM certificates terminated at the shared `finaiance-public` ALB. Each cert
# is referenced from one or more ingresses via
# `alb.ingress.kubernetes.io/certificate-arn` in k8s/*/ingress-alb.yml.
#
# These certs were originally created by hand in the AWS console. To bring
# them under Terraform without rotating ARNs (which would force every ingress
# YAML to be updated), import each one before the first apply:
#
#   terraform import 'aws_acm_certificate.alb["app_aws"]'                       arn:aws:acm:us-east-1:548772673111:certificate/5ab27b4b-4753-424d-810c-664133f34318
#   terraform import 'aws_acm_certificate.alb["api_aws"]'                       arn:aws:acm:us-east-1:548772673111:certificate/f773ccae-2f6f-4c19-9abf-b2e5f1265086
#   terraform import 'aws_acm_certificate.alb["clickhouse_infisical_workspace"]' arn:aws:acm:us-east-1:548772673111:certificate/6063f9cf-0450-4255-ba44-cb172e326f6c
#   terraform import 'aws_acm_certificate.alb["models_monitoring"]'              arn:aws:acm:us-east-1:548772673111:certificate/e0dd1708-b101-4d15-bd59-17fb0b3d4b60
#   terraform import 'aws_acm_certificate.alb["supa_aws"]'                       arn:aws:acm:us-east-1:548772673111:certificate/f9828e74-f70e-4657-879a-245de14b69af
#   terraform import 'aws_acm_certificate.alb["supabasestudio"]'                 arn:aws:acm:us-east-1:548772673111:certificate/88215d99-51b8-4975-925a-a4e49317907d
#   terraform import 'aws_acm_certificate.alb["argocd"]'                         arn:aws:acm:us-east-1:548772673111:certificate/f6081d68-3c25-491e-bd5f-250435158974
#
# Before importing, confirm each cert's actual SAN list matches the map below
# with: `aws acm describe-certificate --certificate-arn <ARN> \
#         --query 'Certificate.{Domain:DomainName,SANs:SubjectAlternativeNames}'`.

locals {
  alb_cert_tags = {
    Project   = "finaiance"
    Component = "alb-ingress"
    ManagedBy = "terraform"
  }

  alb_cert_groups = {
    app_aws = {
      primary = "app-aws.finaiance.com"
      sans    = []
    }
    api_aws = {
      primary = "api-aws.finaiance.com"
      sans    = []
    }
    clickhouse_infisical_workspace = {
      primary = "clickhouse-aws.finaiance.com"
      sans    = ["infisical-aws.finaiance.com", "workspace-aws.finaiance.com"]
    }
    models_monitoring = {
      primary = "models-aws.finaiance.com"
      sans    = ["monitoring.finaiance.com"]
    }
    supa_aws = {
      primary = "supa-aws.finaiance.com"
      sans    = []
    }
    supabasestudio = {
      primary = "supabasestudio.finaiance.com"
      sans    = []
    }
    argocd = {
      primary = "argocd.finaiance.com"
      sans    = []
    }

    app = {
      primary = "app.finaiance.com"
      sans    = []
    }
    api = {
      primary = "api.finaiance.com"
      sans    = []
    }
    clickhouse_infisical_workspace_bare = {
      primary = "clickhouse.finaiance.com"
      sans    = ["infisical.finaiance.com", "workspace.finaiance.com"]
    }
    models = {
      primary = "models.finaiance.com"
      sans    = []
    }
    supa = {
      primary = "supa.finaiance.com"
      sans    = []
    }
  }
}

resource "aws_acm_certificate" "alb" {
  for_each = local.alb_cert_groups

  domain_name               = each.value.primary
  subject_alternative_names = each.value.sans
  validation_method         = "DNS"
  tags                      = local.alb_cert_tags

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_acm_certificate_validation" "alb" {
  for_each = aws_acm_certificate.alb

  certificate_arn = each.value.arn
  validation_record_fqdns = [
    for dvo in each.value.domain_validation_options :
    aws_route53_record.alb_cert_validation[dvo.domain_name].fqdn
  ]
}

output "alb_certificate_arns" {
  description = "ACM cert ARNs by bundle key. Copy into the matching ingress's `alb.ingress.kubernetes.io/certificate-arn` annotation when adding or rotating certs."
  value       = { for k, cert in aws_acm_certificate.alb : k => cert.arn }
}
