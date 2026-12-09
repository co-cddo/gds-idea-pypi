// Private content bucket for the built PEP 503 index (see
// src/gds_idea_pypi's generated _site/). Not publicly readable: CloudFront
// reads it via Origin Access Control only (see cloudfront.tf). The publish
// workflow writes to it using the existing GitActionsDeploymentWorkspacesTF
// GitHub OIDC role's broad account permissions, so no bucket-level write
// grant is made here.
//
// Built from the org's shared S3 module instead of raw aws_s3_bucket
// resources:
// https://github.com/co-cddo/gds-idea-terraform-modules/tree/main/modules/s3
// Pinned to a commit sha (the module repo has no tags/releases yet).
//
// The module always applies a full public-access block and doesn't expose
// a `force_destroy` input, so - unlike the CDK stack this was ported from
// - the bucket must be emptied manually before `terraform destroy`
// succeeds in every environment, not just production.

locals {
  # Computed ourselves, rather than read back from the module, so the
  # bucket policy below (which the module attaches for us via var.policy)
  # doesn't create a dependency cycle on the module's own output.
  bucket_name = "${local.default_resource_name}-index-${local.env}"
  bucket_arn  = "arn:aws:s3:::${local.bucket_name}"
}

module "index_bucket" {
  source = "github.com/co-cddo/gds-idea-terraform-modules//modules/s3?ref=9652fbd67ab2ea5fe03f277777a6fc611d5daccf"

  name              = local.bucket_name
  owner             = var.repository_name
  s3_bucket_logging = local.s3_bucket_logging
}

// Attached directly here, rather than via the module's own `policy`
// input, so the policy's unknown-until-apply dependency on
// aws_cloudfront_distribution.index.arn (used in the SourceArn
// conditions below) doesn't feed into a resource count. The module's
// own aws_s3_bucket_policy.this gates attachment on
// `count = var.policy != "" ? 1 : 0`, and Terraform can't evaluate that
// against an unknown string on the distribution's first create
// ("Invalid count argument") - an unconditional resource like this one
// can have unknown arguments at plan time without issue, only a
// count/for_each needs to be known.
resource "aws_s3_bucket_policy" "index_bucket" {
  bucket     = local.bucket_name
  policy     = data.aws_iam_policy_document.index_bucket.json
  depends_on = [module.index_bucket]
}

data "aws_iam_policy_document" "index_bucket" {
  # Equivalent of CDK's s3.Bucket(..., enforce_ssl=True): deny any request
  # to the bucket that isn't over TLS.
  statement {
    sid    = "DenyInsecureTransport"
    effect = "Deny"
    principals {
      type        = "AWS"
      identifiers = ["*"]
    }
    actions = ["s3:*"]
    resources = [
      local.bucket_arn,
      "${local.bucket_arn}/*",
    ]
    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }

  # OAC's implicit grant in CDK's S3BucketOrigin.with_origin_access_control
  # (s3:GetObject); the AWS provider requires this to be added explicitly.
  statement {
    sid    = "AllowCloudFrontGetObject"
    effect = "Allow"
    principals {
      type        = "Service"
      identifiers = ["cloudfront.amazonaws.com"]
    }
    actions   = ["s3:GetObject"]
    resources = ["${local.bucket_arn}/*"]
    condition {
      test     = "StringEquals"
      variable = "AWS:SourceArn"
      values   = [aws_cloudfront_distribution.index.arn]
    }
  }

  # Without s3:ListBucket too, S3 cannot tell the difference between
  # "object does not exist" and "no permission", and returns 403 for a
  # missing key. uv/pip treat a 403 as fatal rather than falling back to
  # PyPI, which is exactly the bug issue #14 is fixing - so this grant is
  # required, not optional.
  statement {
    sid    = "AllowCloudFrontListBucket"
    effect = "Allow"
    principals {
      type        = "Service"
      identifiers = ["cloudfront.amazonaws.com"]
    }
    actions   = ["s3:ListBucket"]
    resources = [local.bucket_arn]
    condition {
      test     = "StringEquals"
      variable = "AWS:SourceArn"
      values   = [aws_cloudfront_distribution.index.arn]
    }
  }
}
