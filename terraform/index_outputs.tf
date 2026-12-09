output "tf_index_packages" {
  description = "Package names discovered/scanned by the Terraform-native index (see index_*.tf). Written directly into module.index_bucket's \"simple/\" tree and root index.html - the exact same S3 keys publish.yml's Python CLI writes. Both are independent, unsynchronized writers to the same keys (last write wins); see index_render.tf."
  value       = local.package_names
}

output "tf_index_skipped_repos" {
  description = "Repos excluded because they're private, archived, or couldn't be read (mirrors check_repo_public's checks, without aborting the rest of the plan)."
  value       = local.skipped_repos
}

output "tf_index_url" {
  description = "Base URL this Terraform-native index was published to - the same bucket/domain as the Python CLI's own output (module.index_bucket / local.domain_name)."
  value       = "https://${local.domain_name}/simple/"
}
