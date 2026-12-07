"""CDK stack that hosts the gds-idea-pypi index on S3 + CloudFront.

Implements the design agreed in issue #14
(https://github.com/co-cddo/gds-idea-pypi/issues/14): a private S3 bucket
behind a CloudFront distribution using Origin Access Control, a CloudFront
Function that maps directory requests to their index.html, and a narrowly
scoped GitHub-OIDC role that the publish workflow assumes to sync the built
site and invalidate the cache. See infra/README.md for the full rationale
and the open questions that still need deciding (AWS account, org, domain).

Modelled on the stack/props split and tagging conventions used in
gds-idea-cdk-constructs-new, but intentionally does not depend on or reuse
that library's BaseWebStack: this is a public, unauthenticated static site
served directly from CloudFront, not an internal app behind a VPC/ALB.
"""

from __future__ import annotations

from aws_cdk import (
    CfnOutput,
    Duration,
    Stack,
    Tags,
    aws_certificatemanager as acm,
    aws_cloudfront as cloudfront,
    aws_cloudfront_origins as origins,
    aws_iam as iam,
    aws_route53 as route53,
    aws_route53_targets as route53_targets,
    aws_s3 as s3,
)
from constructs import Construct

from props import IndexHostingProps

# Rewrites directory-style requests ("/", "/simple/", "/simple/<pkg>/") to
# their index.html before CloudFront reaches the origin. Any other path
# (e.g. "/simple/hatchling/" for a package we don't host) falls straight
# through to S3 and gets a real 404 - see _grant_cloudfront_list_bucket.
_PATH_REWRITE_FUNCTION_CODE = """
function handler(event) {
    var request = event.request;
    if (request.uri.endsWith('/')) {
        request.uri += 'index.html';
    }
    return request;
}
"""

# Keep 404 (and, as a defence-in-depth translation, 403) responses cached
# briefly rather than for CloudFront's 10-minute default, so a package that
# has just been added shows up quickly without needing a manual
# invalidation, and so a transient misconfiguration doesn't "stick".
_ERROR_RESPONSE_TTL = Duration.seconds(30)


class IndexHostingStack(Stack):
    """Hosts the built PEP 503 index (``_site/``) behind CloudFront.

    Creates:

    - A private S3 bucket for the built site, readable by CloudFront only
      via Origin Access Control.
    - A CloudFront distribution with a Function that rewrites directory
      requests to ``index.html`` and short-cached error responses.
    - An IAM role assumable by the ``props.github_repo`` /
      ``props.github_ref`` GitHub Actions workflow via OIDC, scoped to
      syncing the bucket and invalidating this distribution - nothing else.
    """

    def __init__(self, scope: Construct, construct_id: str, props: IndexHostingProps) -> None:
        """Create the bucket, distribution, and publish role.

        Args:
            scope: The CDK app to create this stack within.
            construct_id: CloudFormation stack id.
            props: Phase, domain, and GitHub trust configuration.
        """
        super().__init__(
            scope,
            construct_id,
            env={"account": props.account_id, "region": "eu-west-2"},
        )
        self.props = props

        self.bucket = self._create_bucket()
        certificate, hosted_zone = self._create_certificate()
        self.distribution = self._create_distribution(certificate)
        self._grant_cloudfront_list_bucket()
        if hosted_zone is not None:
            self._create_dns_record(hosted_zone)
        self.publish_role = self._create_publish_role()

        self._apply_tags()
        self._create_outputs()

    def _create_bucket(self) -> s3.Bucket:
        """Create the private content bucket. Not publicly readable; only
        CloudFront (via OAC) and the publish role may access it."""
        return s3.Bucket(
            self,
            "IndexBucket",
            bucket_name=f"gds-idea-pypi-index-{self.props.phase}",
            block_public_access=s3.BlockPublicAccess.BLOCK_ALL,
            encryption=s3.BucketEncryption.S3_MANAGED,
            enforce_ssl=True,
            removal_policy=self.props.removal_policy,
            auto_delete_objects=self.props.auto_delete_objects,
        )

    def _create_certificate(
        self,
    ) -> tuple[acm.ICertificate | None, route53.IHostedZone | None]:
        """Create a DNS-validated ACM certificate for props.domain_name.

        Returns (None, None) when no domain is configured yet (the issue's
        custom-domain question is still open).

        Note:
            ACM certificates used by CloudFront must be requested in
            us-east-1. This stack deploys to eu-west-2 like every other GDS
            IDEA app, so once a domain is confirmed this will need either a
            cross-region-reference nested stack, or moving this stack to
            us-east-1. See infra/README.md.
        """
        if not self.props.domain_name:
            return None, None

        hosted_zone = route53.HostedZone.from_hosted_zone_attributes(
            self,
            "HostedZone",
            hosted_zone_id=self.props.hosted_zone_id,
            zone_name=self.props.hosted_zone_name,
        )
        certificate = acm.Certificate(
            self,
            "Certificate",
            domain_name=self.props.domain_name,
            validation=acm.CertificateValidation.from_dns(hosted_zone),
        )
        return certificate, hosted_zone

    def _create_distribution(self, certificate: acm.ICertificate | None) -> cloudfront.Distribution:
        """Create the CloudFront distribution in front of the bucket."""
        origin = origins.S3BucketOrigin.with_origin_access_control(self.bucket)

        path_rewrite_function = cloudfront.Function(
            self,
            "PathRewriteFunction",
            code=cloudfront.FunctionCode.from_inline(_PATH_REWRITE_FUNCTION_CODE),
            runtime=cloudfront.FunctionRuntime.JS_2_0,
        )

        return cloudfront.Distribution(
            self,
            "Distribution",
            comment=f"gds-idea-pypi index ({self.props.phase})",
            default_behavior=cloudfront.BehaviorOptions(
                origin=origin,
                viewer_protocol_policy=cloudfront.ViewerProtocolPolicy.REDIRECT_TO_HTTPS,
                cache_policy=cloudfront.CachePolicy.CACHING_OPTIMIZED,
                function_associations=[
                    cloudfront.FunctionAssociation(
                        function=path_rewrite_function,
                        event_type=cloudfront.FunctionEventType.VIEWER_REQUEST,
                    )
                ],
            ),
            error_responses=[
                # Pass real statuses through unchanged (no custom error
                # page) but cache them briefly instead of CloudFront's
                # 10-minute default. 403 is included defensively (e.g. if
                # the ListBucket grant below is ever lost) so a
                # misconfiguration doesn't "stick" for 10 minutes; CloudFront
                # requires a ResponsePagePath to translate the status code
                # itself, which would need a real error object in the
                # bucket, so this intentionally leaves the status as-is.
                cloudfront.ErrorResponse(
                    http_status=404,
                    ttl=_ERROR_RESPONSE_TTL,
                ),
                cloudfront.ErrorResponse(
                    http_status=403,
                    ttl=_ERROR_RESPONSE_TTL,
                ),
            ],
            domain_names=[self.props.domain_name] if self.props.domain_name else None,
            certificate=certificate,
        )

    def _grant_cloudfront_list_bucket(self) -> None:
        """Grant this distribution's OAC principal s3:ListBucket.

        ``S3BucketOrigin.with_origin_access_control`` only grants
        ``s3:GetObject``. Without ``s3:ListBucket`` too, S3 cannot tell the
        difference between "object does not exist" and "no permission", and
        returns 403 for a missing key. uv/pip treat a 403 as fatal rather
        than falling back to PyPI, which is exactly the bug issue #14 is
        trying to fix - so this grant is required, not optional.
        """
        self.bucket.add_to_resource_policy(
            iam.PolicyStatement(
                sid="AllowCloudFrontListBucket",
                principals=[iam.ServicePrincipal("cloudfront.amazonaws.com")],
                actions=["s3:ListBucket"],
                resources=[self.bucket.bucket_arn],
                conditions={
                    "StringEquals": {
                        "AWS:SourceArn": (
                            f"arn:aws:cloudfront::{self.account}:distribution/"
                            f"{self.distribution.distribution_id}"
                        )
                    }
                },
            )
        )

    def _create_dns_record(self, hosted_zone: route53.IHostedZone) -> None:
        """Alias props.domain_name to the distribution."""
        route53.ARecord(
            self,
            "AliasRecord",
            zone=hosted_zone,
            record_name=self.props.domain_name,
            target=route53.RecordTarget.from_alias(
                route53_targets.CloudFrontTarget(self.distribution)
            ),
        )

    def _create_publish_role(self) -> iam.Role:
        """Create the role the publish workflow assumes via GitHub OIDC.

        Scoped to exactly what ``aws s3 sync --delete`` plus a CloudFront
        invalidation need, and only assumable by
        ``props.github_repo`` on ``props.github_ref`` - nothing else. This
        is deliberately separate from the broader ``cdk-{phase}-deploy``
        roles used to deploy this stack itself (see
        gds-idea-workflows-catalogue's cd_workflow_cdk.yml), which are not
        appropriate for a routine content-publish step.
        """
        oidc_provider = iam.OpenIdConnectProvider.from_open_id_connect_provider_arn(
            self,
            "GitHubOidcProvider",
            f"arn:aws:iam::{self.account}:oidc-provider/token.actions.githubusercontent.com",
        )

        role = iam.Role(
            self,
            "PublishRole",
            assumed_by=iam.FederatedPrincipal(
                oidc_provider.open_id_connect_provider_arn,
                conditions={
                    "StringEquals": {
                        "token.actions.githubusercontent.com:aud": "sts.amazonaws.com"
                    },
                    "StringLike": {
                        "token.actions.githubusercontent.com:sub": (
                            f"repo:{self.props.github_repo}:ref:{self.props.github_ref}"
                        )
                    },
                },
                assume_role_action="sts:AssumeRoleWithWebIdentity",
            ),
            description=(
                "Assumed by the gds-idea-pypi publish workflow to sync the built "
                "index to S3 and invalidate CloudFront."
            ),
            max_session_duration=Duration.hours(1),
        )

        self.bucket.grant_read_write(role)
        role.add_to_policy(
            iam.PolicyStatement(
                actions=["cloudfront:CreateInvalidation"],
                resources=[
                    f"arn:aws:cloudfront::{self.account}:distribution/"
                    f"{self.distribution.distribution_id}"
                ],
            )
        )
        return role

    def _apply_tags(self) -> None:
        """Apply the standard GDS IDEA tag set (see tagging.IdeaTags in
        gds-idea-cdk-constructs-new), reproduced locally to avoid an
        otherwise-unneeded dependency on that library from this stack."""
        tags = {
            "Environment": "production" if self.props.phase == "prod" else "development",
            "ManagedBy": "cdk",
            "Repository": self.props.repository,
            "AppName": "gds-idea-pypi-index",
        }
        for key, value in tags.items():
            Tags.of(self).add(key, value)

    def _create_outputs(self) -> None:
        """Emit everything the publish workflow and operators need."""
        CfnOutput(self, "BucketName", value=self.bucket.bucket_name)
        CfnOutput(self, "DistributionId", value=self.distribution.distribution_id)
        CfnOutput(
            self,
            "DistributionDomainName",
            value=self.distribution.distribution_domain_name,
        )
        CfnOutput(self, "PublishRoleArn", value=self.publish_role.role_arn)
        CfnOutput(
            self,
            "IndexUrl",
            value=(
                f"https://{self.props.domain_name}/simple/"
                if self.props.domain_name
                else f"https://{self.distribution.distribution_domain_name}/simple/"
            ),
        )
