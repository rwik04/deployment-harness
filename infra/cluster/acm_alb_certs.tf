# ACM certificates terminated at this cluster's ALB. Each cert is referenced
# from one or more ingresses via `alb.ingress.kubernetes.io/certificate-arn`
# (k8s/*/ingress-alb.yml for the original cluster, clusters/<name>/* overlays
# for additional clusters).
#
# Bundle keys are for_each keys in state — renaming a key on a live cluster
# replaces the cert and changes its ARN.

locals {
  alb_cert_tags = {
    Project   = var.name_prefix
    Component = "alb-ingress"
    ManagedBy = "terraform"
  }
}

resource "aws_acm_certificate" "alb" {
  for_each = var.alb_cert_groups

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
