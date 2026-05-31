# ACM certificates terminated at the shared `finaiance-public` ALB. Each cert
# is referenced from one or more ingresses via
# `alb.ingress.kubernetes.io/certificate-arn` in k8s/*/ingress-alb.yml.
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
    app = {
      primary = "app.finaiance.com"
      sans    = []
    }
    api = {
      primary = "api.finaiance.com"
      sans    = []
    }
    clickhouse_infisical_workspace = {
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
    supabasestudio = {
      primary = "supabasestudio.finaiance.com"
      sans    = []
    }
    argocd = {
      primary = "argocd.finaiance.com"
      sans    = []
    }
    langfuse = {
      primary = "langfuse.finaiance.com"
      sans    = []
    }
    # Original cert was issued as `models-aws` + `monitoring`. Kept that
    # shape to preserve the ARN; the `models-aws` SAN is unused but its
    # validation CNAME stays in Route 53 so renewal succeeds.
    monitoring = {
      primary = "models-aws.finaiance.com"
      sans    = ["monitoring.finaiance.com"]
    }

    # Legacy `-aws` cert retained for Infisical (which stays on the `-aws`
    # hostname because every ESO ClusterSecretStore.hostAPI points there and
    # Infisical's own SITE_URL/HOST is set to `-aws`). The cert keeps its
    # original primary + SANs to preserve the ARN — `clickhouse-aws` and
    # `workspace-aws` are no longer routed to but their validation CNAMEs
    # remain in Route 53 so ACM auto-renewal still succeeds.
    infisical_aws = {
      primary = "clickhouse-aws.finaiance.com"
      sans    = ["infisical-aws.finaiance.com", "workspace-aws.finaiance.com"]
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
