variable "parent_domain_name" {
  description = "Analytical hub domain name"
  type        = map(string)
  default = {
    "development" = "gds-idea.click"
    "production"  = "gds-idea.io"
  }
}

variable "waf_arn" {
  description = "WAF arn"
  type        = map(string)
  default = {
    "development" = "arn:aws:wafv2:eu-west-2:992382722318:regional/webacl/gds-idea-auth_waf/4579dad9-1266-41ba-b471-8de45a00c524"
    "production"  = "arn:aws:wafv2:eu-west-2:588077357019:regional/webacl/gds-idea-auth_waf/fb47cf3e-4fd4-47ff-a35d-0317149a2005"
  }
}

variable "s3_bucket_logging" {
  description = "S3 bucket logging name"
  type        = map(string)
  default = {
    "development" = "gds-idea-s3buckets-access-logs-development"
    "production"  = "gds-idea-s3buckets-access-logs-production"
  }
}

variable "domain_name_prefix" {
  description = "Pypi domain name prefix"
  type        = string
  default     = "pypi"
}

locals {
  # e.g. "pypi.gds-idea.click" in development, "pypi.gds-idea.io" in
  # production. Always set - unlike the CDK version this was ported from,
  # there's no "no custom domain" mode: every environment has an entry in
  # var.parent_domain_name.
  domain_name = "${var.domain_name_prefix}.${var.parent_domain_name[local.env]}"

  # Keep 404 (and, as a defence-in-depth translation, 403) responses cached
  # briefly rather than for CloudFront's 10-minute default, so a package
  # that has just been added shows up quickly without needing a manual
  # invalidation, and so a transient misconfiguration doesn't "stick".
  error_response_ttl = 30
  waf_arn            = var.waf_arn[local.env]
  s3_bucket_logging  = var.s3_bucket_logging[local.env]
}
