"""Configuration for the index-hosting CDK stack."""

from __future__ import annotations

from dataclasses import dataclass

from aws_cdk import RemovalPolicy

# Account IDs for the two AWS accounts already used for GDS IDEA CDK apps
# (see gds-idea-workflows-catalogue's cd_workflow_cdk.yml / ci_cdk_diff.yml).
# Reusing them resolves issue #14's "which AWS account hosts the index?"
# open question by convention, but this has not been explicitly confirmed
# with the team - see infra/README.md.
DEV_ACCOUNT_ID = "992382722318"
PROD_ACCOUNT_ID = "588077357019"

# Region used for every other GDS IDEA CDK app in this org. Kept here even
# though CloudFront/S3 are not region-bound, so a future custom domain's ACM
# certificate (which must live in us-east-1) is an explicit exception rather
# than a silent default. See infra/README.md "Custom domain" section.
REGION = "eu-west-2"


@dataclass(frozen=True)
class IndexHostingProps:
    """Configuration for :class:`stack.IndexHostingStack`.

    Attributes:
        phase: Deployment phase, "dev" or "prod". Selects the removal policy
            and is used to namespace the bucket name.
        repository: Bare GitHub repository name, used for tagging only.
        github_repo: "org/repo" slug trusted to assume the publish role via
            GitHub OIDC.
        github_ref: Git ref (e.g. "refs/heads/main") trusted to assume the
            publish role. Narrow this to a protected branch in production.
        domain_name: Custom domain for the distribution. None (the default)
            means CloudFront's own *.cloudfront.net domain is used - the
            issue's "custom domain" question is still open, see
            infra/README.md.
        hosted_zone_id: Route 53 hosted zone id for domain_name. Required if
            domain_name is set.
        hosted_zone_name: Route 53 hosted zone apex name for domain_name.
            Required if domain_name is set.
    """

    phase: str = "dev"
    repository: str = "gds-idea-pypi"
    github_repo: str = "co-cddo/gds-idea-pypi"
    github_ref: str = "refs/heads/main"
    domain_name: str | None = None
    hosted_zone_id: str | None = None
    hosted_zone_name: str | None = None

    def __post_init__(self) -> None:
        """Validate phase and domain/hosted-zone pairing."""
        if self.phase not in ("dev", "prod"):
            raise ValueError(f"phase must be 'dev' or 'prod', got {self.phase!r}")
        if self.domain_name and not (self.hosted_zone_id and self.hosted_zone_name):
            raise ValueError(
                "hosted_zone_id and hosted_zone_name are required when domain_name is set"
            )

    @property
    def account_id(self) -> str:
        """AWS account id for this phase."""
        return PROD_ACCOUNT_ID if self.phase == "prod" else DEV_ACCOUNT_ID

    @property
    def removal_policy(self) -> RemovalPolicy:
        """Bucket removal policy: retain published index data in prod."""
        return RemovalPolicy.RETAIN if self.phase == "prod" else RemovalPolicy.DESTROY

    @property
    def auto_delete_objects(self) -> bool:
        """Whether the bucket can be emptied automatically on stack deletion."""
        return self.phase != "prod"
