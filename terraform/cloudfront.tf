// CloudFront distribution in front of the index bucket: Origin Access
// Control (no public bucket access), a Function that rewrites directory
// requests to index.html, and short-cached error responses so a newly
// published package shows up quickly without a manual invalidation.

resource "aws_cloudfront_origin_access_control" "index" {
  name                              = "${local.default_resource_name}-index-${local.env}"
  description                       = "OAC for the gds-idea-pypi index bucket (${local.env})"
  origin_access_control_origin_type = "s3"
  signing_behavior                  = "always"
  signing_protocol                  = "sigv4"
}

resource "aws_cloudfront_function" "path_rewrite" {
  name    = "${local.default_resource_name}-path-rewrite-${local.env}"
  runtime = "cloudfront-js-2.0"
  comment = "Rewrites directory requests to their index.html"
  publish = true
  code    = file("${path.module}/files/path-rewrite.js")
}

data "aws_cloudfront_cache_policy" "caching_optimized" {
  name = "Managed-CachingOptimized"
}

data "aws_cloudfront_response_headers_policy" "security_headers" {
  name = "Managed-SecurityHeadersPolicy"
}

resource "aws_cloudfront_distribution" "index" {
  #checkov:skip=CKV_AWS_310: "Origin failover needs a second, kept-in-sync S3 origin; this index deliberately has a single bucket with no cross-region replication (see CKV_AWS_144 skip in s3.tf's module), so failover isn't applicable here."
  #checkov:skip=CKV_AWS_86: "CloudFront standard logging delivers via an S3 ACL grant to the awslogsdelivery account, which requires the destination bucket's Object Ownership to allow ACLs (BucketOwnerPreferred/ObjectWriter). The shared logging bucket (local.s3_bucket_logging, managed in gds-idea-aws) defaults to BucketOwnerEnforced (ACLs disabled), so CreateDistribution fails with InvalidArgument if logging_config is set - see the gds-idea-aws repo for that bucket's config. Not worth a second, ACL-enabled bucket just for this."
  comment             = "gds-idea-pypi index (${local.env})"
  enabled             = true
  is_ipv6_enabled     = true
  aliases             = [local.domain_name]
  web_acl_id          = aws_wafv2_web_acl.index.arn
  default_root_object = "index.html"

  origin {
    # Built from local.bucket_name rather than read back from
    # module.index_bucket (see s3.tf), to keep the s3 module's bucket
    # policy from creating a dependency cycle through this distribution's
    # own arn.
    domain_name              = "${local.bucket_name}.s3.${var.aws_region}.amazonaws.com"
    origin_id                = local.bucket_name
    origin_access_control_id = aws_cloudfront_origin_access_control.index.id
  }

  default_cache_behavior {
    allowed_methods            = ["GET", "HEAD"]
    cached_methods             = ["GET", "HEAD"]
    target_origin_id           = local.bucket_name
    viewer_protocol_policy     = "redirect-to-https"
    cache_policy_id            = data.aws_cloudfront_cache_policy.caching_optimized.id
    response_headers_policy_id = data.aws_cloudfront_response_headers_policy.security_headers.id

    function_association {
      event_type   = "viewer-request"
      function_arn = aws_cloudfront_function.path_rewrite.arn
    }
  }

  # Pass real statuses through unchanged (no custom error page) but cache
  # them briefly instead of CloudFront's 10-minute default. 403 is
  # included defensively (e.g. if the ListBucket grant in s3.tf is ever
  # lost) so a misconfiguration doesn't "stick" for 10 minutes; CloudFront
  # requires a response_page_path to translate the status code itself,
  # which would need a real error object in the bucket, so this
  # intentionally leaves the status as-is.
  custom_error_response {
    error_code            = 404
    error_caching_min_ttl = local.error_response_ttl
  }

  custom_error_response {
    error_code            = 403
    error_caching_min_ttl = local.error_response_ttl
  }

  restrictions {
    geo_restriction {
      restriction_type = "whitelist"
      locations        = ["GB"]
    }
  }

  viewer_certificate {
    acm_certificate_arn = module.hosted_zone.certificate_arn_global
    ssl_support_method  = "sni-only"
    # Matches cdk.json's
    # "@aws-cdk/aws-cloudfront:defaultSecurityPolicyTLSv1.2_2021" context.
    minimum_protocol_version = "TLSv1.2_2021"
  }
}
