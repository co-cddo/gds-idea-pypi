variable "parent_domain_name" {
  description = "Analytical hub domain name"
  type        = map(string)
  default = {
    "development" = "gds-idea.click"
    "production"  = "gds-idea.io"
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
}
