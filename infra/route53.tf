locals {
  finaiance_dns_tags = {
    Project   = "finaiance"
    Component = "dns"
    ManagedBy = "terraform"
  }
}

# Public hosted zone for finaiance.com — migrated from DigitalOcean.
#
# Cutover: `terraform apply` builds the zone and records below, then update
# the NS records at the domain registrar with the four values returned in the
# `finaiance_com_nameservers` output. The DigitalOcean zone can be deleted
# once resolution has shifted (give it the registrar NS TTL, typically 24h).
#
# Intentionally not migrated from the DigitalOcean zone:
#   - Bare service A records still pinned to DO droplets
#     (meridian.*, forecastor.*, flash.*, modeler.*, etc.). Re-point each one
#     to the shared ALB when that service moves to EKS.
#   - Legacy self-hosted mail server: `mail.finaiance.com` A, its priority-10
#     MX entry, the `mail._domainkey` DKIM, and the matching
#     `v=spf1 mx a:mail.finaiance.com ~all` SPF — superseded by Google
#     Workspace.
#   - Broken/duplicate records in DO: stale `_dmarc` with `p=none`, the
#     `smtp.google.com` MX (not a valid Google receiver), the empty
#     `api.finaiance.com` A, the duplicate `models.finaiance.com` A, and the
#     `_autodiscover._tcp` SRV whose target is malformed.

resource "aws_route53_zone" "finaiance_com" {
  name = "finaiance.com"
  tags = local.finaiance_dns_tags
}

# ---------------------------------------------------------------------------
# Static site — apex + www → CloudFront
# ---------------------------------------------------------------------------

resource "aws_route53_record" "static_site_apex" {
  zone_id = aws_route53_zone.finaiance_com.zone_id
  name    = "finaiance.com"
  type    = "A"

  alias {
    name                   = aws_cloudfront_distribution.static_site.domain_name
    zone_id                = aws_cloudfront_distribution.static_site.hosted_zone_id
    evaluate_target_health = false
  }
}

resource "aws_route53_record" "static_site_www" {
  zone_id = aws_route53_zone.finaiance_com.zone_id
  name    = "www.finaiance.com"
  type    = "A"

  alias {
    name                   = aws_cloudfront_distribution.static_site.domain_name
    zone_id                = aws_cloudfront_distribution.static_site.hosted_zone_id
    evaluate_target_health = false
  }
}

# CNAMEs ACM polls on every renewal of the static-site certificate.
resource "aws_route53_record" "static_site_cert_validation" {
  for_each = {
    for dvo in aws_acm_certificate.static_site.domain_validation_options : dvo.domain_name => {
      name   = dvo.resource_record_name
      type   = dvo.resource_record_type
      record = dvo.resource_record_value
    }
  }

  zone_id         = aws_route53_zone.finaiance_com.zone_id
  name            = each.value.name
  type            = each.value.type
  records         = [each.value.record]
  ttl             = 60
  allow_overwrite = true
}

# ---------------------------------------------------------------------------
# Shared ALB — Kubernetes service hostnames
# ---------------------------------------------------------------------------
# The AWS Load Balancer Controller builds one ALB from the `finaiance-public`
# IngressGroup and tags it with `ingress.k8s.aws/stack=finaiance-public`.
# Looking it up by tag lets the ALIAS records auto-track the ALB if it is
# ever recreated.

data "aws_lb" "finaiance_public" {
  tags = {
    "ingress.k8s.aws/stack" = "finaiance-public"
  }
}

locals {
  # Service hostnames served by the shared ALB. New ingresses on the
  # `finaiance-public` group only need a line added here.
  alb_service_hosts = toset([
    "app-aws.finaiance.com",
    "api-aws.finaiance.com",
    "workspace-aws.finaiance.com",
    "supa-aws.finaiance.com",
    "supabasestudio.finaiance.com",
    "infisical-aws.finaiance.com",
    "clickhouse-aws.finaiance.com",
    "models-aws.finaiance.com",
    "argocd.finaiance.com",
    "monitoring.finaiance.com",

    "app.finaiance.com",
    "api.finaiance.com",
    "workspace.finaiance.com",
    "supa.finaiance.com",
    "infisical.finaiance.com",
    "clickhouse.finaiance.com",
    "models.finaiance.com",
  ])

}

resource "aws_route53_record" "alb_service" {
  for_each = local.alb_service_hosts
  zone_id  = aws_route53_zone.finaiance_com.zone_id
  name     = each.value
  type     = "A"

  alias {
    name                   = data.aws_lb.finaiance_public.dns_name
    zone_id                = data.aws_lb.finaiance_public.zone_id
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

  zone_id         = aws_route53_zone.finaiance_com.zone_id
  name            = each.value.name
  type            = each.value.type
  ttl             = 60
  records         = [each.value.record]
  allow_overwrite = true
}

# ---------------------------------------------------------------------------
# Email — Google Workspace
# ---------------------------------------------------------------------------

resource "aws_route53_record" "google_mx" {
  zone_id = aws_route53_zone.finaiance_com.zone_id
  name    = "finaiance.com"
  type    = "MX"
  ttl     = 3600

  records = [
    "1 aspmx.l.google.com.",
    "5 alt1.aspmx.l.google.com.",
    "5 alt2.aspmx.l.google.com.",
    "10 alt3.aspmx.l.google.com.",
    "10 alt4.aspmx.l.google.com.",
  ]
}

# DKIM exceeds the 255-char DNS character-string limit, so it must be stored
# as a single TXT record with two quoted chunks. Resolvers concatenate them.
resource "aws_route53_record" "google_dkim" {
  zone_id = aws_route53_zone.finaiance_com.zone_id
  name    = "google._domainkey.finaiance.com"
  type    = "TXT"
  ttl     = 3600

  records = [
    "v=DKIM1; k=rsa; p=MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEAx/9W2wpzD/SZHmTWbF3dsVHDbYpP9rU0ui9if+Dcz6EMZ43bp4Yag01/2/AAAlRW8QnuV95D4+9o47YhIZ8CGxMRJdeRn0MyERy2T2QxGbh2o7kLSedk9V73Bwt1Iav7POj7kcAwk6HYDjOIuiDb43vdYd7dk7Ox3pv1QD5J\" \"JS2tA/5siMg7sxz0eLXe0szi84QI2kV4irI+pV0SNXaNAeU02+e6zIAxQzdOEXuDVPV/T22VQRCaiNilnJv1Kyea4yRAxYs9hcAtsLPr05qwRsJ2dov8Dcc8YisNc9pIa5wylpJ6x2nNixhxGAgHGUt/ZlnTsPm7Mh++ATlgKWnPOwIDAQAB",
  ]
}

resource "aws_route53_record" "dmarc" {
  zone_id = aws_route53_zone.finaiance_com.zone_id
  name    = "_dmarc.finaiance.com"
  type    = "TXT"
  ttl     = 3600

  records = [
    "v=DMARC1; p=reject; rua=mailto:postmaster@finaiance.com, mailto:dmarc@finaiance.com; pct=100; adkim=s; aspf=s.",
  ]
}

# Apex TXT bundle: SPF plus third-party domain-ownership tokens. DNS allows
# only one TXT record set per name, so all values share this resource.
resource "aws_route53_record" "apex_txt" {
  zone_id = aws_route53_zone.finaiance_com.zone_id
  name    = "finaiance.com"
  type    = "TXT"
  ttl     = 3600

  records = [
    "v=spf1 include:_spf.google.com ~all",
    "google-site-verification=7u_3DMS4B8Lskw4Q_FihTv_oXlgO3-VfbU2QhJ_Zs3c",
    "D2165156",
  ]
}

# Google Workspace domain-ownership challenge CNAME.
resource "aws_route53_record" "google_workspace_verification" {
  zone_id = aws_route53_zone.finaiance_com.zone_id
  name    = "ck6m2nhd3m4k.finaiance.com"
  type    = "CNAME"
  ttl     = 43200
  records = ["gv-nldoqum3r7kyyj.dv.googlehosted.com."]
}

# ---------------------------------------------------------------------------
# Legacy GoDaddy / Secureserver email helpers — preserved verbatim so any
# inbox still relaying through Secureserver keeps working. Confirm nothing
# depends on these and drop this block in a follow-up.
# ---------------------------------------------------------------------------

resource "aws_route53_record" "secureserver_email" {
  zone_id = aws_route53_zone.finaiance_com.zone_id
  name    = "email.finaiance.com"
  type    = "CNAME"
  ttl     = 43200
  records = ["email.secureserver.net."]
}

resource "aws_route53_record" "secureserver_dkim_1" {
  zone_id = aws_route53_zone.finaiance_com.zone_id
  name    = "secureserver1._domainkey.finaiance.com"
  type    = "CNAME"
  ttl     = 43200
  records = ["s1.dkim.finaiance_com.5cb.onsecureserver.net."]
}

resource "aws_route53_record" "secureserver_dkim_2" {
  zone_id = aws_route53_zone.finaiance_com.zone_id
  name    = "secureserver2._domainkey.finaiance.com"
  type    = "CNAME"
  ttl     = 43200
  records = ["s2.dkim.finaiance_com.5cb.onsecureserver.net."]
}

# ---------------------------------------------------------------------------
# Other verification tokens
# ---------------------------------------------------------------------------

resource "aws_route53_record" "gh_finai_e_verification" {
  zone_id = aws_route53_zone.finaiance_com.zone_id
  name    = "_gh-finai-e.finaiance.com"
  type    = "TXT"
  ttl     = 3600
  records = ["a4e144baeb"]
}

# ---------------------------------------------------------------------------
# Outputs
# ---------------------------------------------------------------------------

output "finaiance_com_zone_id" {
  description = "Route 53 zone ID for finaiance.com — reference this from per-service DNS records."
  value       = aws_route53_zone.finaiance_com.zone_id
}

output "finaiance_com_nameservers" {
  description = "Set these four NS values at the domain registrar to cut over from DigitalOcean."
  value       = aws_route53_zone.finaiance_com.name_servers
}
