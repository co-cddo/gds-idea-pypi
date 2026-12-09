// Step 3: translate github.py's release/asset/package-name/import-name
// parsing into HCL. HCL for-expressions have no imperative statements, so
// each transformation is its own `locals` block chained off the previous
// one (readable left-to-right, mirrors the Python functions' pipeline).
//
// Asset hashing is intentionally skipped (see index_variables.tf /
// AGENTS.md decision log) - every asset's sha256 is always "".
locals {
  # Mirrors github._TAG_VERSION_RE. RE2-compatible (no backreferences or
  # lookaheads), so it works unmodified with Terraform's regex().
  tag_version_pattern = "^v?\\.?(\\d+(?:\\.\\d+)*(?:[-._]?(?:a|b|rc|dev|post)\\d*)?)$"
}

locals {
  # Per-repo list of releases whose tag parses as a version, with assets
  # classified as wheel/sdist (mirrors the first pass of get_releases:
  # building `assets` from rel["assets"], before the has_built_asset /
  # tarball fallback). Tags that don't parse as a version are dropped
  # entirely here (mirrors `if version is None: continue`). The `if`
  # condition guards the `regex()` call: Terraform skips evaluating the
  # value expression for excluded elements.
  releases_by_repo = {
    for k, r in local.public_repos : k => [
      for rel in jsondecode(data.github_rest_api.releases[k].body) : {
        tag = rel.tag_name
        # regex() with exactly one capture group returns a 1-element
        # tuple, not a bare string - [0] unwraps it so rel.version below
        # (and the tarball fallback filename at line 67) can interpolate
        # it directly.
        version = regex(local.tag_version_pattern, rel.tag_name)[0]
        # GitHub returns a JSON null (not a missing key) for tarball_url
        # on some releases - `null != ""` is true in Terraform, so a
        # plain `try(rel.tarball_url, "")` does not catch that case.
        # coalesce() treats both null and "" as "no value" and errors if
        # every argument is empty, so the outer try() normalises that
        # error (and a genuinely missing key) to "" too.
        tarball_url = try(coalesce(rel.tarball_url, ""), "")
        assets = [
          for a in [
            for asset in try(rel.assets, []) : {
              filename = asset.name
              url      = asset.browser_download_url
              is_wheel = can(regex("\\.whl$", asset.name))
              is_sdist = (
                can(regex("\\.tar\\.gz$", asset.name)) &&
                can(regex("-\\d+(?:\\.\\d+)+$", trimsuffix(asset.name, ".tar.gz")))
              )
            }
          ] : a if a.is_wheel || a.is_sdist
        ]
      }
      if can(regex(local.tag_version_pattern, rel.tag_name))
    ]
  }
}

locals {
  # Mirrors get_releases' has_built_asset / tarball_url fallback: if no
  # wheel/sdist asset was found, fall back to GitHub's auto-generated
  # tarball (named "{repo}-{version}.tar.gz", same as the Python
  # fallback_name) when tarball_url is set; otherwise the release ends up
  # with zero assets and is dropped in releases_final below. sha256 is
  # added here (always "") to every asset, built or fallback.
  releases_with_assets = {
    for k, rels in local.releases_by_repo : k => [
      for rel in rels : merge(rel, {
        assets = length(rel.assets) > 0 ? [
          for a in rel.assets : {
            filename = a.filename
            url      = a.url
            sha256   = ""
            is_wheel = a.is_wheel
            is_sdist = a.is_sdist
          }
          ] : (
          rel.tarball_url != "" ? [{
            filename = "${local.public_repos[k].repo}-${rel.version}.tar.gz"
            url      = rel.tarball_url
            sha256   = ""
            is_wheel = false
            is_sdist = true
          }] : []
        )
      })
    ]
  }
}

locals {
  # Mirrors `if assets: releases.append(...)` - drop any release left with
  # zero assets after the fallback above (no built asset and no
  # tarball_url).
  releases_final = {
    for k, rels in local.releases_with_assets : k => [
      for rel in rels : rel if length(rel.assets) > 0
    ]
  }
}

locals {
  # Mirrors _package_name_from_wheel: first wheel filename encountered
  # (release listing order, like Python's) determines the package name,
  # falling back to _package_name_from_repo (the repo name itself) if no
  # wheel was ever published. _normalise_name's regex-replace is inlined
  # as `replace(x, "/[-_.]+/", "-")` (leading/trailing "/" mark the second
  # arg as a regex rather than a literal substring).
  wheel_filenames = {
    for k, rels in local.releases_final : k => flatten([
      for rel in rels : [for a in rel.assets : a.filename if a.is_wheel]
    ])
  }

  package_name = {
    for k, r in local.public_repos : k => (
      length(local.wheel_filenames[k]) > 0 && length(split("-", local.wheel_filenames[k][0])) >= 3
      ? lower(replace(split("-", local.wheel_filenames[k][0])[0], "/[-_.]+/", "-"))
      : lower(replace(r.repo, "/[-_.]+/", "-"))
    )
  }
}

locals {
  # Mirrors get_import_names: prefer pyproject.toml's
  # [tool.hatch.build.targets.wheel.packages], stripping a leading "src/"
  # and surrounding "/" from each entry; otherwise fall back to listing
  # directories under src/ (excluding dotdirs). GitHub's Contents API
  # returns base64 content with embedded newlines every ~60 chars - Go's
  # base64decode() (unlike Python's lenient b64decode) errors on those, so
  # they're stripped first.
  pyproject_decoded = {
    for k, r in local.public_repos : k => (
      data.github_rest_api.pyproject_toml[k].code == 200
      ? provider::toml::decode(base64decode(replace(jsondecode(data.github_rest_api.pyproject_toml[k].body).content, "\n", "")))
      : null
    )
  }

  pyproject_wheel_packages = {
    for k, r in local.public_repos : k => (
      local.pyproject_decoded[k] != null
      ? try(local.pyproject_decoded[k].tool.hatch.build.targets.wheel.packages, [])
      : []
    )
  }

  src_dir_entries = {
    for k, r in local.public_repos : k => (
      data.github_rest_api.src_dir[k].code == 200
      ? jsondecode(data.github_rest_api.src_dir[k].body)
      : []
    )
  }

  import_names = {
    for k, r in local.public_repos : k => (
      length(local.pyproject_wheel_packages[k]) > 0
      ? [for p in local.pyproject_wheel_packages[k] : trim(trimprefix(p, "src/"), "/")]
      : sort([
        for e in local.src_dir_entries[k] : e.name
        if e.type == "dir" && !startswith(e.name, ".")
      ])
    )
  }
}

locals {
  # Mirrors __main__.py's all_packages: list[PackageReleases] - every
  # successfully-scanned (public) repo gets an entry, even with zero
  # releases (it still gets an empty per-package page in index_render.tf).
  packages = [
    for k, r in local.public_repos : {
      org          = r.org
      repo         = r.repo
      package_name = local.package_name[k]
      import_names = local.import_names[k]
      releases     = local.releases_final[k]
    }
  ]
}
