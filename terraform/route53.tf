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
// This does not create a dependency cycle with cloudfront.tf's use of
// module.hosted_zone.certificate_arn_global: Terraform's dependency graph
// is per-resource, not per-module, and the alias record below and the
// certificate are two unrelated resources - the alias record depends on
// aws_cloudfront_distribution.index, which in turn depends on
// aws_acm_certificate_validation.global (via this module's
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
}

// The module can create this A-alias record itself (alias_name /
// alias_zone_id inputs), but its own aws_route53_record.alias is gated by
// `count = var.alias_name == "" || var.alias_zone_id == "" ? 0 : 1` -
// on a first apply (or any apply replacing the distribution),
// aws_cloudfront_distribution.index.domain_name/.hosted_zone_id are
// unknown until apply, and Terraform can't evaluate a count expression
// against an unknown value ("Invalid count argument"). Creating the
// record directly here instead, with no count, sidesteps that: an
// unconditional resource's arguments may be unknown at plan time, only
// a count/for_each needs to be known.
resource "aws_route53_record" "alias" {
  #checkov:skip=CKV2_AWS_23: "This A record's alias block points it at aws_cloudfront_distribution.index - it does have an attached resource."
  zone_id = module.hosted_zone.hosted_zone_id
  name    = module.hosted_zone.name
  type    = "A"

  alias {
    name                   = aws_cloudfront_distribution.index.domain_name
    zone_id                = aws_cloudfront_distribution.index.hosted_zone_id
    evaluate_target_health = false
  }
}
