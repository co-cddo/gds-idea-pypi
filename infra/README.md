# infra/ — S3 + CloudFront index hosting

CDK app implementing the hosting half of
[issue #14](https://github.com/co-cddo/gds-idea-pypi/issues/14): move the
built index off GitHub Pages (which returns intermittent 503s for missing
paths, breaking uv's fallback-to-PyPI behaviour) onto a private S3 bucket
behind CloudFront.

Modelled on the stack/props split, tagging, and docstring conventions used
in [gds-idea-cdk-constructs-new](https://github.com/co-cddo/gds-idea-cdk-constructs-new),
and deployed with the reusable workflows in
[gds-idea-workflows-catalogue](https://github.com/co-cddo/gds-idea-workflows-catalogue).
It does **not** depend on or extend `gds-idea-cdk-constructs-new`'s
`BaseWebStack`/`StaticSite` constructs: those assume an internal app behind
a VPC, ALB, and Cognito, which is the wrong shape for a public,
unauthenticated static index that `uv`/`pip` need to reach directly.

## What it creates

- A private S3 bucket (`IndexBucket`) — no public access, CloudFront reads
  it via Origin Access Control only.
- A CloudFront distribution with:
  - a CloudFront Function that rewrites directory requests (`/`,
    `/simple/`, `/simple/<pkg>/`) to their `index.html`;
  - an extra bucket-policy statement granting the distribution's OAC
    principal `s3:ListBucket` (not just `s3:GetObject`) — **this is the fix
    for the bug in the issue**: without it S3 returns 403 for a missing
    key, and `uv`/`pip` treat a 403 as fatal instead of falling back to
    PyPI;
  - short-cached (30s) error responses for 404 and 403, so a newly
    published package shows up quickly and a transient misconfiguration
    doesn't "stick" for CloudFront's default 10 minutes.
- Standard GDS IDEA tags (`Environment`, `ManagedBy`, `Repository`,
  `AppName`), reproduced locally rather than taking a dependency on
  `gds-idea-cdk-constructs-new`'s `tagging.IdeaTags` for just four key/value
  pairs.

This stack does **not** create its own publish-time IAM role. Publishing
(`aws s3 sync` + `cloudfront create-invalidation` in
`.github/workflows/publish.yml`) reuses the existing `cdk-prod-deploy`
GitHub OIDC role that `gds-idea-workflows-catalogue`'s `cd_workflow_cdk.yml`
already uses to deploy this stack itself, rather than a bespoke
narrowly-scoped role. That role is broader than a routine content-publish
step strictly needs (it has whatever permissions CDK deploys need in
general, not just S3/CloudFront), but it means there is only one GitHub
OIDC role to manage for this repo instead of two. If that trade-off ever
needs revisiting, reintroducing a dedicated, narrowly-scoped publish role
in `infra/stack.py` is straightforward.

## Open questions (from issue #14) — not yet resolved

These are deliberately left as safe defaults rather than guesses, so the
stack is deployable today without blocking on them:

- **Which AWS account hosts the index?** This app reuses the two accounts
  every other GDS IDEA CDK app already uses (`992382722318` dev /
  `588077357019` prod, see `props.py`), because that's what's required to
  use the catalogue's `cd_workflow_cdk.yml`/`ci_cdk_diff.yml` unmodified —
  but nobody has explicitly confirmed this is where this specific workload
  (a public, unauthenticated CDN, unlike the internal apps those accounts
  otherwise host) should live. Confirm with the team before relying on it
  long-term.
- **Custom domain** (`domain_name`/`hosted_zone_id`/`hosted_zone_name` in
  `IndexHostingProps`): unset by default, so the index is served from
  CloudFront's own `*.cloudfront.net` domain. Once a subdomain and DNS
  owner are agreed, note that **the ACM certificate must be requested in
  us-east-1**, while this stack deploys to `eu-west-2` like every other app
  in the org — adding a domain will need either a small us-east-1 nested
  stack with `crossRegionReferences=True`, or moving this whole stack to
  us-east-1 (which is also a legitimate option, since neither S3 nor
  CloudFront are meaningfully region-bound).
- **Which org do the package repos move to, and who owns this repo after
  the move?** Out of scope for this stack — it only affects `live.py`'s
  GitHub download-URL regexes and `config.toml`, not the hosting infra.

## Deploying

```bash
cd gds-idea-pypi   # repo root — cdk.json lives there
uv sync --all-extras
source .venv/bin/activate
cdk synth --context phase=dev     # or phase=prod
cdk deploy --context phase=dev
```

### CI/CD

Two new workflows call the shared catalogue workflows unmodified:

- `.github/workflows/cdk-ci.yml` → `ci_cdk_diff.yml` (comments a `cdk diff`
  on PRs targeting `dev`/`prod`).
- `.github/workflows/cdk-deploy.yml` → `cd_workflow_cdk.yml` (deploys on
  push to `dev`/`prod`).

**These require `dev` and `prod` long-lived branches in this repo**, which
don't exist yet — this repo currently only has `main`. Creating them (and
deciding how `main`'s existing Pages-publish schedule/dispatch triggers
coexist with a `dev`/`prod` CDK-deploy model) is a repo-process decision for
the team, not something made unilaterally here. Until those branches exist,
`cdk-deploy.yml` simply never triggers.

### After the first deploy

Read `BucketName` and `DistributionId` from the stack outputs and set them
as repository variables (`INDEX_BUCKET_NAME`, `INDEX_DISTRIBUTION_ID`) so
`.github/workflows/publish.yml`'s S3-sync step (currently a no-op guarded on
`INDEX_BUCKET_NAME` being set — see the main `publish.yml` and issue #14's
rollout step 2, "publish to both Pages and S3 for a while") starts actually
publishing there too. No new role or secret is needed: that step assumes
`cdk-prod-deploy` directly, the same role `cdk-deploy.yml` uses to deploy
this stack.

## Testing

```bash
uv run pytest infra/tests
```

Uses `aws_cdk.assertions.Template`, matching `gds-idea-cdk-constructs-new`'s
testing conventions. No AWS credentials or network access needed — these
are synth-time assertions against the generated CloudFormation template.
