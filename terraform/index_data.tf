// Step 2: per-repo GitHub data. One github_rest_api call per repo per
// endpoint - mirrors check_repo_public / get_releases / get_import_names.
// github_rest_api never errors on non-2xx, so 404s (e.g. missing
// pyproject.toml or src/ dir) are handled by checking `.code` rather than
// failing the plan.

data "github_rest_api" "repo_info" {
  for_each = local.repos_to_scan
  endpoint = "repos/${each.value.org}/${each.value.repo}"
}

data "github_rest_api" "releases" {
  for_each = local.repos_to_scan
  endpoint = "repos/${each.value.org}/${each.value.repo}/releases?per_page=100&page=1"
}

data "github_rest_api" "pyproject_toml" {
  for_each = local.repos_to_scan
  endpoint = "repos/${each.value.org}/${each.value.repo}/contents/pyproject.toml"
}

data "github_rest_api" "src_dir" {
  for_each = local.repos_to_scan
  endpoint = "repos/${each.value.org}/${each.value.repo}/contents/src"
}

locals {
  # Mirrors check_repo_public: exclude private/archived repos (and any
  # repo whose metadata we couldn't fetch at all) rather than failing the
  # whole plan - there's no equivalent of __main__.py's per-repo
  # try/except + "failed repos" report in a `terraform plan`, so these are
  # silently skipped instead; see the tf_index_skipped_repos output.
  public_repos = {
    for k, r in local.repos_to_scan : k => r
    if data.github_rest_api.repo_info[k].code == 200
    && !jsondecode(data.github_rest_api.repo_info[k].body).private
    && !jsondecode(data.github_rest_api.repo_info[k].body).archived
  }

  skipped_repos = [for k, r in local.repos_to_scan : k if !contains(keys(local.public_repos), k)]
}
