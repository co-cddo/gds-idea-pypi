// Step 4: render the parsed data (local.packages, see index_locals.tf)
// into static HTML, mirroring index.py's generate_index /
// generate_landing_page - then upload it directly into the *same*
// "simple/" tree and root index.html as the Python-generated index, in
// the same bucket (module.index_bucket, see s3.tf). Per explicit
// instruction, there is no separate key prefix: this Terraform run and
// publish.yml's Python CLI run both write the exact same S3 keys in the
// same bucket, so whichever one runs most recently wins. publish.yml is
// intentionally left untouched (see AGENTS.md decision log) - running
// both independently is a known, accepted last-writer-wins race, not a
// bug. No new CloudFront/OAC/bucket-policy resources are needed: the
// existing distribution and bucket policy already cover the whole
// bucket.
//
// Releases are listed in GitHub API order (newest first, GitHub's
// default) rather than being re-sorted by parsed version like
// index.py does - Terraform has no semver-aware sort function, and
// re-sorting lexically by the raw tag string would be less faithful to
// the Python output than simply preserving GitHub's own ordering. This
// only affects display order on the landing/package pages, not which
// links are present.
//
// Asset URLs are not HTML-escaped (unlike index.py's html.escape calls):
// repo names, git tags, and GitHub release asset filenames are all
// restricted by GitHub/PyPI naming rules to a safe character set
// (alphanumerics, "-", "_", ".", "/") and can never contain
// "&"/"<"/">"/'"', so escaping would be a no-op here. HCL also has no
// user-defined functions (only provider-defined ones), so an escape
// helper would otherwise have to be repeated inline at every call site.
locals {
  output_dir = "${path.module}/generated"

  package_names = sort([for p in local.packages : p.package_name])

  package_pages = {
    for p in local.packages : p.package_name => {
      package_name = p.package_name
      links = flatten([
        for rel in p.releases : [
          for a in rel.assets : {
            filename = a.filename
            href     = a.sha256 != "" ? "${a.url}#sha256=${a.sha256}" : a.url
          }
        ]
      ])
    }
  }
}

resource "local_file" "simple_root" {
  filename = "${local.output_dir}/simple/index.html"
  content  = templatefile("${path.module}/templates/simple_root.tftpl", { package_names = local.package_names })
}

resource "local_file" "simple_package" {
  for_each = local.package_pages
  filename = "${local.output_dir}/simple/${each.key}/index.html"
  content  = templatefile("${path.module}/templates/simple_package.tftpl", each.value)
}

resource "local_file" "landing" {
  filename = "${local.output_dir}/index.html"
  content  = templatefile("${path.module}/templates/landing.tftpl", { packages = local.packages })
}

resource "aws_s3_object" "simple_root" {
  bucket       = module.index_bucket.name
  key          = "simple/index.html"
  content      = local_file.simple_root.content
  content_type = "text/html"
}

resource "aws_s3_object" "simple_package" {
  for_each     = local.package_pages
  bucket       = module.index_bucket.name
  key          = "simple/${each.key}/index.html"
  content      = local_file.simple_package[each.key].content
  content_type = "text/html"
}

resource "aws_s3_object" "landing" {
  bucket       = module.index_bucket.name
  key          = "index.html"
  content      = local_file.landing.content
  content_type = "text/html"
}
