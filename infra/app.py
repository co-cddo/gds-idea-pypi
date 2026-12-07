#!/usr/bin/env python3
"""CDK app entry point for the gds-idea-pypi index-hosting stack (issue #14).

Run via the repo-root ``cdk.json`` ("app": "python infra/app.py"), which is
what lets gds-idea-workflows-catalogue's cd_workflow_cdk.yml / ci_cdk_diff.yml
reusable workflows invoke it with no changes - those workflows run
``cdk synth``/``cdk deploy`` from the checked-out repo root.

Phase (dev/prod) comes from the --context phase=<dev|prod> flag, matching
every other GDS IDEA CDK app in this org. AWS account and region are not
read from the environment: they come from props.IndexHostingProps, which
hardcodes the two shared GDS IDEA accounts (see props.py) so that this app
can only ever be deployed where the catalogue's OIDC roles expect it.

Custom domain / Route 53 hosted zone are still an open question from issue
#14 ("which subdomain, and who owns the DNS?") - until that's answered this
deploys without one, serving the index from CloudFront's own domain.
"""

from __future__ import annotations

import aws_cdk as cdk

from props import IndexHostingProps
from stack import IndexHostingStack

app = cdk.App()

phase = app.node.try_get_context("phase") or "dev"
props = IndexHostingProps(phase=phase)

IndexHostingStack(app, f"GdsIdeaPypiIndexHosting-{phase}", props=props)

app.synth()
