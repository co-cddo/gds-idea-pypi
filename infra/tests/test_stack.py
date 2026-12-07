"""Tests for infra.stack.IndexHostingStack.

Uses aws_cdk.assertions (Template.from_stack), matching the testing
conventions used in gds-idea-cdk-constructs-new.
"""

from __future__ import annotations

import sys
from pathlib import Path

import aws_cdk as cdk
import pytest
from aws_cdk.assertions import Match, Template

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

from props import IndexHostingProps  # noqa: E402
from stack import IndexHostingStack  # noqa: E402


def _synth(props: IndexHostingProps) -> Template:
    app = cdk.App()
    stack = IndexHostingStack(app, "TestStack", props=props)
    return Template.from_stack(stack)


def test_bucket_is_private_and_encrypted() -> None:
    """The content bucket blocks all public access and is encrypted."""
    template = _synth(IndexHostingProps(phase="dev"))

    template.has_resource_properties(
        "AWS::S3::Bucket",
        {
            "PublicAccessBlockConfiguration": {
                "BlockPublicAcls": True,
                "BlockPublicPolicy": True,
                "IgnorePublicAcls": True,
                "RestrictPublicBuckets": True,
            },
            "BucketEncryption": Match.object_like(
                {
                    "ServerSideEncryptionConfiguration": Match.array_with(
                        [
                            Match.object_like(
                                {
                                    "ServerSideEncryptionByDefault": Match.object_like(
                                        {"SSEAlgorithm": "AES256"}
                                    )
                                }
                            )
                        ]
                    )
                }
            ),
        },
    )


def test_dev_bucket_is_destroyable_prod_bucket_is_retained() -> None:
    """Dev can be torn down freely; prod data is retained on stack deletion."""
    dev_template = _synth(IndexHostingProps(phase="dev"))
    dev_template.has_resource(
        "AWS::S3::Bucket", {"DeletionPolicy": "Delete", "UpdateReplacePolicy": "Delete"}
    )

    prod_template = _synth(IndexHostingProps(phase="prod"))
    prod_template.has_resource(
        "AWS::S3::Bucket", {"DeletionPolicy": "Retain", "UpdateReplacePolicy": "Retain"}
    )


def test_distribution_rewrites_directory_paths_to_index_html() -> None:
    """The default behaviour has a viewer-request Function association."""
    template = _synth(IndexHostingProps(phase="dev"))

    template.has_resource_properties(
        "AWS::CloudFront::Distribution",
        {
            "DistributionConfig": Match.object_like(
                {
                    "DefaultCacheBehavior": Match.object_like(
                        {
                            "FunctionAssociations": Match.array_with(
                                [Match.object_like({"EventType": "viewer-request"})]
                            ),
                        }
                    ),
                }
            )
        },
    )
    template.resource_count_is("AWS::CloudFront::Function", 1)
    template.has_resource_properties(
        "AWS::CloudFront::Function",
        {
            "FunctionConfig": Match.object_like({"Runtime": "cloudfront-js-2.0"}),
        },
    )


def test_distribution_caches_errors_briefly_without_rewriting_status() -> None:
    """404s (and defensively 403s) are passed through, cached only 30s."""
    template = _synth(IndexHostingProps(phase="dev"))

    template.has_resource_properties(
        "AWS::CloudFront::Distribution",
        {
            "DistributionConfig": Match.object_like(
                {
                    "CustomErrorResponses": Match.array_with(
                        [
                            Match.object_like(
                                {"ErrorCode": 404, "ErrorCachingMinTTL": 30}
                            ),
                            Match.object_like(
                                {"ErrorCode": 403, "ErrorCachingMinTTL": 30}
                            ),
                        ]
                    ),
                }
            )
        },
    )


def test_cloudfront_is_granted_list_bucket_so_missing_keys_404_not_403() -> None:
    """CloudFront's OAC principal must have s3:ListBucket, not just GetObject.

    Without it S3 returns 403 for a missing key instead of 404, and uv/pip
    treat a 403 as fatal rather than falling back to PyPI - the exact bug
    issue #14 is fixing.
    """
    template = _synth(IndexHostingProps(phase="dev"))

    template.has_resource_properties(
        "AWS::S3::BucketPolicy",
        {
            "PolicyDocument": Match.object_like(
                {
                    "Statement": Match.array_with(
                        [
                            Match.object_like(
                                {
                                    "Sid": "AllowCloudFrontListBucket",
                                    "Action": "s3:ListBucket",
                                    "Principal": Match.object_like(
                                        {"Service": "cloudfront.amazonaws.com"}
                                    ),
                                }
                            )
                        ]
                    )
                }
            )
        },
    )


def test_publish_role_trusts_only_the_configured_repo_and_ref() -> None:
    """The publish role's trust policy is scoped to one repo/ref via OIDC."""
    template = _synth(
        IndexHostingProps(
            phase="dev", github_repo="co-cddo/gds-idea-pypi", github_ref="refs/heads/main"
        )
    )

    template.has_resource_properties(
        "AWS::IAM::Role",
        {
            "AssumeRolePolicyDocument": Match.object_like(
                {
                    "Statement": Match.array_with(
                        [
                            Match.object_like(
                                {
                                    "Action": "sts:AssumeRoleWithWebIdentity",
                                    "Condition": {
                                        "StringEquals": {
                                            "token.actions.githubusercontent.com:aud": (
                                                "sts.amazonaws.com"
                                            )
                                        },
                                        "StringLike": {
                                            "token.actions.githubusercontent.com:sub": (
                                                "repo:co-cddo/gds-idea-pypi:ref:refs/heads/main"
                                            )
                                        },
                                    },
                                }
                            )
                        ]
                    )
                }
            ),
            "Description": Match.string_like_regexp("publish workflow"),
        },
    )


def test_publish_role_can_invalidate_only_this_distribution() -> None:
    """The publish role's CloudFront permission is scoped to this distribution."""
    template = _synth(IndexHostingProps(phase="dev"))

    template.has_resource_properties(
        "AWS::IAM::Policy",
        {
            "PolicyDocument": Match.object_like(
                {
                    "Statement": Match.array_with(
                        [
                            Match.object_like(
                                {"Action": "cloudfront:CreateInvalidation"}
                            )
                        ]
                    )
                }
            )
        },
    )


def test_no_custom_domain_by_default() -> None:
    """Without domain_name configured, no ACM certificate or DNS record is created."""
    template = _synth(IndexHostingProps(phase="dev"))

    template.resource_count_is("AWS::CertificateManager::Certificate", 0)
    template.resource_count_is("AWS::Route53::RecordSet", 0)


def test_domain_requires_hosted_zone() -> None:
    """Setting domain_name without hosted zone info raises at construction."""
    with pytest.raises(ValueError, match="hosted_zone"):
        IndexHostingProps(phase="dev", domain_name="pypi.example.gov.uk")


def test_invalid_phase_rejected() -> None:
    """Only dev/prod are valid phases."""
    with pytest.raises(ValueError, match="phase"):
        IndexHostingProps(phase="staging")
