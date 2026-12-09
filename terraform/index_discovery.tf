// Step 1: discover candidate repos per org (mirrors github.discover_repos),
// then union with each org's explicit `packages` list (mirrors
// config.toml's [[packages]] / __main__.py's repos_to_scan).
//
// github.discover_repos in the Python CLI paginates fully (loops until a
// page comes back empty). Terraform data sources can't loop based on
// another data source's result at plan time the same way, so instead
// this fetches a fixed, generous number of pages per org
// (discovery_pages * 100 repos) unconditionally. GitHub returns 200 with
// an empty `[]` body for any page past the last one, so over-fetching is
// harmless - co-cddo alone already has 142 public repos (was previously
// only fetching page 1 / the first 100, which silently dropped repos
// like gds-idea-pkg-awsprofile that sort after that cutoff). Raise
// discovery_pages if an org's public repo count ever exceeds it.
locals {
  discovery_orgs  = { for o in var.index_orgs : o.org => o if o.repo_prefix != "" }
  discovery_pages = 10

  discovery_org_pages = {
    for pair in setproduct(keys(local.discovery_orgs), range(1, local.discovery_pages + 1)) :
    "${pair[0]}:${pair[1]}" => { org = pair[0], page = pair[1] }
  }
}

data "github_rest_api" "org_repos" {
  for_each = local.discovery_org_pages
  endpoint = "orgs/${each.value.org}/repos?type=public&per_page=100&page=${each.value.page}"
}

locals {
  discovered_repos = flatten([
    for org, cfg in local.discovery_orgs : [
      for page in range(1, local.discovery_pages + 1) : [
        for repo in jsondecode(data.github_rest_api.org_repos["${org}:${page}"].body) : {
          org  = org
          repo = repo.name
        }
        if !repo.archived && startswith(repo.name, cfg.repo_prefix)
      ]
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
