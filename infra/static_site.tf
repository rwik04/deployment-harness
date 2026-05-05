locals {
  static_site_tags = {
    Project   = "finaiance"
    Component = "static-site"
    ManagedBy = "terraform"
  }

  # AWS-managed CloudFront policies. IDs are stable and documented:
  # https://docs.aws.amazon.com/AmazonCloudFront/latest/DeveloperGuide/using-managed-cache-policies.html
  static_site_cache_policy_caching_optimized = "658327ea-f89d-4fab-a63d-7e88639e58f6"
  static_site_response_headers_security      = "67f7725c-6f97-4210-82d7-5512b31e9d03"
}

# ---------------------------------------------------------------------------
# S3 origin bucket — private, served only via CloudFront OAC
# ---------------------------------------------------------------------------

resource "aws_s3_bucket" "static_site" {
  bucket = var.static_site_bucket_name
  tags   = local.static_site_tags
}

resource "aws_s3_bucket_public_access_block" "static_site" {
  bucket                  = aws_s3_bucket.static_site.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "static_site" {
  bucket = aws_s3_bucket.static_site.id
  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

data "aws_iam_policy_document" "static_site" {
  statement {
    sid       = "AllowCloudFrontServicePrincipalReadOnly"
    effect    = "Allow"
    actions   = ["s3:GetObject"]
    resources = ["${aws_s3_bucket.static_site.arn}/*"]

    principals {
      type        = "Service"
      identifiers = ["cloudfront.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "AWS:SourceArn"
      values   = [aws_cloudfront_distribution.static_site.arn]
    }
  }
}

resource "aws_s3_bucket_policy" "static_site" {
  bucket = aws_s3_bucket.static_site.id
  policy = data.aws_iam_policy_document.static_site.json

  depends_on = [aws_s3_bucket_public_access_block.static_site]
}

# ---------------------------------------------------------------------------
# ACM certificate (CloudFront requires us-east-1, which is the provider region)
# ---------------------------------------------------------------------------

resource "aws_acm_certificate" "static_site" {
  domain_name               = var.static_site_domain_name
  subject_alternative_names = var.static_site_subject_alternative_names
  validation_method         = "DNS"

  tags = local.static_site_tags

  lifecycle {
    create_before_destroy = true
  }
}

# DNS lives in DigitalOcean, so Terraform cannot create the validation
# records. With validation_record_fqdns omitted, this resource just polls
# ACM until the cert is ISSUED — that is the window to add CNAMEs in DO.
resource "aws_acm_certificate_validation" "static_site" {
  certificate_arn = aws_acm_certificate.static_site.arn

  timeouts {
    create = "60m"
  }
}

# ---------------------------------------------------------------------------
# CloudFront distribution + OAC
# ---------------------------------------------------------------------------

resource "aws_cloudfront_origin_access_control" "static_site" {
  name                              = "${var.static_site_bucket_name}-oac"
  description                       = "OAC for ${var.static_site_domain_name}"
  origin_access_control_origin_type = "s3"
  signing_behavior                  = "always"
  signing_protocol                  = "sigv4"
}

resource "aws_cloudfront_distribution" "static_site" {
  enabled             = true
  is_ipv6_enabled     = true
  comment             = "${var.static_site_domain_name} static site"
  default_root_object = var.static_site_index_document
  price_class         = var.static_site_price_class
  aliases             = concat([var.static_site_domain_name], var.static_site_subject_alternative_names)
  http_version        = "http2and3"
  tags                = local.static_site_tags

  origin {
    origin_id                = "s3-${aws_s3_bucket.static_site.id}"
    domain_name              = aws_s3_bucket.static_site.bucket_regional_domain_name
    origin_access_control_id = aws_cloudfront_origin_access_control.static_site.id
  }

  default_cache_behavior {
    target_origin_id       = "s3-${aws_s3_bucket.static_site.id}"
    viewer_protocol_policy = "redirect-to-https"
    allowed_methods        = ["GET", "HEAD"]
    cached_methods         = ["GET", "HEAD"]
    compress               = true

    cache_policy_id            = local.static_site_cache_policy_caching_optimized
    response_headers_policy_id = local.static_site_response_headers_security
  }

  # SPA-friendly fallback: render index.html for missing keys instead of XML errors.
  custom_error_response {
    error_code            = 403
    response_code         = 404
    response_page_path    = "/${var.static_site_error_document}"
    error_caching_min_ttl = 10
  }

  custom_error_response {
    error_code            = 404
    response_code         = 404
    response_page_path    = "/${var.static_site_error_document}"
    error_caching_min_ttl = 10
  }

  restrictions {
    geo_restriction {
      restriction_type = "none"
    }
  }

  viewer_certificate {
    acm_certificate_arn      = aws_acm_certificate_validation.static_site.certificate_arn
    ssl_support_method       = "sni-only"
    minimum_protocol_version = "TLSv1.2_2021"
  }
}

# ---------------------------------------------------------------------------
# Outputs
# ---------------------------------------------------------------------------

output "static_site_bucket_name" {
  description = "S3 bucket holding the site assets. Use with `aws s3 sync` to publish."
  value       = aws_s3_bucket.static_site.id
}

output "static_site_distribution_id" {
  description = "CloudFront distribution ID. Use for cache invalidations after a deploy."
  value       = aws_cloudfront_distribution.static_site.id
}

output "static_site_cloudfront_domain_name" {
  description = "CloudFront domain. Point your DigitalOcean CNAME at this value."
  value       = aws_cloudfront_distribution.static_site.domain_name
}

output "static_site_acm_certificate_arn" {
  description = "ARN of the ACM certificate used by the distribution."
  value       = aws_acm_certificate.static_site.arn
}

output "static_site_acm_validation_records" {
  description = "Add each of these as a CNAME record in DigitalOcean while terraform apply waits."
  value = [
    for opt in aws_acm_certificate.static_site.domain_validation_options : {
      name  = opt.resource_record_name
      type  = opt.resource_record_type
      value = opt.resource_record_value
    }
  ]
}
