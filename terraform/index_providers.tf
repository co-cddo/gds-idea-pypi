// Terraform-native reimplementation of src/gds_idea_pypi (see the other
// index_*.tf files). This writes directly into the exact same
// module.index_bucket "simple/" tree and root index.html that
// publish.yml's Python CLI writes (see index_render.tf) - both are
// independent, unsynchronized writers to the same S3 keys by design
// (last apply/run wins). publish.yml is deliberately not modified by any
// of this.
//
// The github/toml/local provider *requirements* live in terraform.tf's
// required_providers block (a module may only have one), alongside aws -
// only the provider *configuration* blocks live here.

// A single, token-authenticated (or anonymous) client is enough: every
// data source below addresses a fully-qualified "owner/repo" REST path
// itself (via github_rest_api), so there's no need for one provider alias
// per org the way there is for the two AWS regions in terraform.tf.
//
// Reads the GITHUB_TOKEN environment variable by default (same mechanism
// src/gds_idea_pypi/github.py's make_client uses for its Authorization
// header) - set it in CI/locally to avoid GitHub's very low anonymous
// rate limit. Unlike the Python CLI, this provider does not also fall
// back to GH_TOKEN, so CI must export GITHUB_TOKEN specifically for
// `terraform plan`/`apply` against this config.
provider "github" {}

// Requires no configuration - see
// https://registry.terraform.io/providers/Tobotimus/toml/latest/docs
provider "toml" {}
