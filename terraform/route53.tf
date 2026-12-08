// Dedicated hosted zone and ACM certificate for local.domain_name, via the
// org's shared hosted_zone module:
// https://github.com/co-cddo/gds-idea-terraform-modules/tree/main/modules/hosted_zone
// Pinned to a commit sha (the module repo has no tags/releases yet).
//
// The module creates the zone, delegates it from the parent zone
// (var.parent_domain_name's zone gets an NS record pointing at this
// zone's name servers) and provisions a DNS-validated ACM certificate.
// certificate_regions = "global" because the certificate is only used by
// CloudFront below, which requires certificates to live in us-east-1
// regardless of which region the rest of the stack deploys to
// (eu-west-2) - hence passing in the aws.us-east-1 provider alias
// declared in terraform.tf.
//
// Keeping the pypi index's records in their own zone, rather than adding
// them directly to the shared parent zone, means this stack owns and can
// fully manage (e.g. destroy and recreate) its own DNS records without
// touching the parent zone's other entries.
//
// The module also creates the A-alias record pointing at the CloudFront
// distribution (via alias_name/alias_zone_id below). This does not create
// a dependency cycle with cloudfront.tf's use of
// module.hosted_zone.certificate_arn_global: Terraform's dependency graph
// is per-resource, not per-module, and the alias record and the
// certificate are two unrelated resources inside the module - the alias
// record depends on aws_cloudfront_distribution.index, which in turn
// depends on aws_acm_certificate_validation.global (via this module's
// certificate_arn_global output), not on the alias record itself.
module "hosted_zone" {
  source = "github.com/co-cddo/gds-idea-terraform-modules//modules/hosted_zone?ref=77b3931110d1112412ecff3b31543fe745e397b7"

  providers = {
    aws           = aws
    aws.us_east_1 = aws.us-east-1
  }

  domain_name          = local.domain_name
  resource_name_prefix = local.default_resource_name
  parent_domain_name   = var.parent_domain_name[local.env]
  certificate_regions  = "global"

  alias_name    = aws_cloudfront_distribution.index.domain_name
  alias_zone_id = aws_cloudfront_distribution.index.hosted_zone_id
}
