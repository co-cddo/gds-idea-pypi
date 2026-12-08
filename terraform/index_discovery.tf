// Step 1: discover candidate repos per org (mirrors github.discover_repos),
// then union with each org's explicit `packages` list (mirrors
// config.toml's [[packages]] / __main__.py's repos_to_scan).
//
// Single page only (up to 100 repos per org) - matches the scale of these
// two orgs today; github.discover_repos in the Python CLI paginates fully,
// so this is a known simplification if either org ever exceeds 100 public
// repos.
locals {
  discovery_orgs = { for o in var.index_orgs : o.org => o if o.repo_prefix != "" }
}

data "github_rest_api" "org_repos" {
  for_each = local.discovery_orgs
  endpoint = "orgs/${each.key}/repos?type=public&per_page=100&page=1"
}

locals {
  discovered_repos = flatten([
    for org, cfg in local.discovery_orgs : [
      for repo in jsondecode(data.github_rest_api.org_repos[org].body) : {
        org  = org
        repo = repo.name
      }
      if !repo.archived && startswith(repo.name, cfg.repo_prefix)
    ]
  ])

  explicit_repos = flatten([
    for o in var.index_orgs : [
      for repo in o.packages : { org = o.org, repo = repo }
    ]
  ])

  # Dedupe explicit + discovered by "org/repo" (mirrors __main__.py's
  # `repos_to_scan: set[str]`, keyed per-org here since this spans orgs).
  repos_to_scan = {
    for r in concat(local.discovered_repos, local.explicit_repos) :
    "${r.org}/${r.repo}" => r
  }
}
