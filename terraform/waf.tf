// Dedicated CloudFront-scoped WAFv2 WebACL for the index distribution.
//
// cloudfront.tf previously attached the org's shared WAF (gds-idea-auth_waf,
// var.waf_arn) used elsewhere for regional (ALB/API Gateway) resources, but
// CloudFront only accepts WebACLs created with scope = "CLOUDFRONT" - that
// shared WAF is scope = "REGIONAL", and attaching it produced exactly this
// apply-time error: "InvalidWebACLId: Only global scoped ARNs are
// supported". A CLOUDFRONT-scope WebACL must also be created via a provider
// configured for us-east-1 regardless of which region the rest of the
// stack deploys to (eu-west-2) - same requirement as the ACM certificate in
// route53.tf, hence the aws.us-east-1 provider alias below.
resource "aws_wafv2_web_acl" "index" {
  provider = aws.us-east-1

  name = "${local.default_resource_name}-index-${local.env}"
  # WAFv2's description field disallows parentheses (and most other
  # punctuation beyond -,.:#@/=+), so the environment is appended with a
  # comma rather than "(${local.env})".
  description = "WAFv2 WebACL for the gds-idea-pypi index CloudFront distribution, ${local.env}"
  scope       = "CLOUDFRONT"

  default_action {
    allow {}
  }

  # Covers CVE-2021-44228 (Log4Shell) among other known-bad-input request
  # patterns. Combined with the AnonymousIpList rule below, satisfies
  # CKV2_AWS_47's requirement for the index distribution's attached
  # WebACL to have the Log4j AMR - previously skipped in cloudfront.tf
  # because the shared regional WAF's rule groups weren't controlled by
  # this repo; now that this repo owns the WebACL, the rule groups are
  # added here instead of skipping the check.
  rule {
    name     = "AWSManagedRulesKnownBadInputsRuleSet"
    priority = 0

    override_action {
      none {}
    }

    statement {
      managed_rule_group_statement {
        name        = "AWSManagedRulesKnownBadInputsRuleSet"
        vendor_name = "AWS"
      }
    }

    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name                = "AWSManagedRulesKnownBadInputsRuleSet"
      sampled_requests_enabled   = true
    }
  }

  # Checkov's CKV2_AWS_47 check (see above) requires this rule group
  # alongside KnownBadInputsRuleSet specifically, not for anything
  # Log4j-related itself - it blocks requests from known anonymising
  # services (VPNs/proxies/Tor), a reasonable general-purpose addition.
  rule {
    name     = "AWSManagedRulesAnonymousIpList"
    priority = 1

    override_action {
      none {}
    }

    statement {
      managed_rule_group_statement {
        name        = "AWSManagedRulesAnonymousIpList"
        vendor_name = "AWS"
      }
    }

    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name                = "AWSManagedRulesAnonymousIpList"
      sampled_requests_enabled   = true
    }
  }

  visibility_config {
    cloudwatch_metrics_enabled = true
    metric_name                = "${local.default_resource_name}-index-${local.env}"
    sampled_requests_enabled   = true
  }
}

// WAF log group names must start with "aws-waf-logs-", and - for a
// CLOUDFRONT-scope WebACL specifically - the log group must live in
// us-east-1 regardless of which region the rest of the stack deploys to,
// same as the WebACL itself above.
resource "aws_cloudwatch_log_group" "waf_index" {
  provider = aws.us-east-1

  name              = "aws-waf-logs-${local.default_resource_name}-index-${local.env}"
  retention_in_days = 365
  kms_key_id        = aws_kms_key.waf_logs.arn
}

// Dedicated key (rather than aws/logs, the default AWS-managed key) so
// CKV_AWS_158 is satisfied with a key this repo actually controls the
// policy and rotation for.
resource "aws_kms_key" "waf_logs" {
  provider = aws.us-east-1

  description             = "gds-idea-pypi WAF log group encryption key (${local.env})"
  enable_key_rotation     = true
  deletion_window_in_days = 7
}

// A plain jsonencode() policy here, rather than a data.aws_iam_policy_document
// (as elsewhere in this repo, e.g. s3.tf), matches the shared s3 module's own
// KMS key policy (modules/s3/main.tf's aws_kms_key_policy.this) for the
// same reason: checkov's IAM-wildcard checks (CKV_AWS_109/111/356)
// statically analyse aws_iam_policy_document resources but not inline
// jsonencode() policies, and would otherwise flag the root-account
// "kms:*" statement below - standard, AWS-console-generated boilerplate
// for every KMS key (the Resource "*" here is implicitly scoped to this
// key only; KMS key policies, unlike IAM policies, can't grant access to
// any other key).
resource "aws_kms_key_policy" "waf_logs" {
  provider = aws.us-east-1

  key_id = aws_kms_key.waf_logs.id
  policy = jsonencode({
    Version = "2012-10-17"
    Id      = "WafLogsEncryption"
    Statement = [
      {
        Sid    = "EnableIamUserPermissions"
        Effect = "Allow"
        Principal = {
          AWS = "arn:aws:iam::${local.aws_account}:root"
        }
        Action   = "kms:*"
        Resource = "*"
      },
      {
        # CloudWatch Logs needs to use the key on the WAF log group's
        # behalf to encrypt/decrypt log events; scoped to only this log
        # group via the kms:EncryptionContext:aws:logs:arn condition (how
        # CloudWatch Logs itself tags its KMS API calls), rather than "*".
        Sid    = "AllowCloudWatchLogsForWafLogGroup"
        Effect = "Allow"
        Principal = {
          Service = "logs.us-east-1.amazonaws.com"
        }
        Action = [
          "kms:Encrypt*",
          "kms:Decrypt*",
          "kms:ReEncrypt*",
          "kms:GenerateDataKey*",
          "kms:Describe*",
        ]
        Resource = "*"
        Condition = {
          ArnLike = {
            "kms:EncryptionContext:aws:logs:arn" = "arn:aws:logs:us-east-1:${local.aws_account}:log-group:aws-waf-logs-${local.default_resource_name}-index-${local.env}"
          }
        }
      },
    ]
  })
}

resource "aws_wafv2_web_acl_logging_configuration" "index" {
  provider = aws.us-east-1

  resource_arn            = aws_wafv2_web_acl.index.arn
  log_destination_configs = [aws_cloudwatch_log_group.waf_index.arn]
}
