# ---------------------------------------------------------------------------
# Cluster ALB — Kubernetes service hostnames
# ---------------------------------------------------------------------------
# The AWS Load Balancer Controller builds one ALB from this cluster's
# IngressGroup (var.ingress_group_name) and tags it with
# `ingress.k8s.aws/stack=<group name>`. Looking it up by tag lets the ALIAS
# records auto-track the ALB if it is ever recreated.
#
# Chicken-and-egg on a fresh cluster: the ALB only exists after the controller
# (installed by this same stack) reconciles the first ingress. Bring a new
# cluster up with create_alb_dns_records=false, then flip to true and re-apply.

data "aws_lb" "finaiance_public" {
  count = var.create_alb_dns_records ? 1 : 0

  tags = {
    "ingress.k8s.aws/stack" = var.ingress_group_name
  }
}

resource "aws_route53_record" "alb_service" {
  for_each = var.create_alb_dns_records ? var.alb_service_hosts : toset([])
  zone_id  = var.route53_zone_id
  name     = each.value
  type     = "A"

  alias {
    name                   = data.aws_lb.finaiance_public[0].dns_name
    zone_id                = data.aws_lb.finaiance_public[0].zone_id
    evaluate_target_health = false
  }
}

# ACM validation CNAMEs for every ALB cert, keyed by the domain they prove
# ownership of. Sourced from the cert resources in acm_alb_certs.tf so SANs
# are picked up automatically.
resource "aws_route53_record" "alb_cert_validation" {
  for_each = merge([
    for cert in aws_acm_certificate.alb : {
      for dvo in cert.domain_validation_options : dvo.domain_name => {
        name   = dvo.resource_record_name
        type   = dvo.resource_record_type
        record = dvo.resource_record_value
      }
    }
  ]...)

  zone_id         = var.route53_zone_id
  name            = each.value.name
  type            = each.value.type
  ttl             = 60
  records         = [each.value.record]
  allow_overwrite = true
}
