// App-level configuration for the Terraform-native index (see the other
// index_*.tf files). Deliberately NOT read from config.toml: config.toml
// only supports a single org and is the Python CLI's own config (loaded
// by src/gds_idea_pypi/config.py) - per explicit instruction, it stays
// untouched, and the org list lives here instead so this port can span
// more than one org.
variable "index_orgs" {
  description = <<-EOT
    Orgs to browse for packages, mirroring config.toml's [index]/[[packages]]
    but able to span more than one org. For each entry:
      - repo_prefix: auto-discover non-archived public repos whose name
        starts with this prefix (mirrors github.discover_repos). Set to ""
        to disable discovery for that org.
      - packages: additional repos to scan explicitly even if they don't
        match repo_prefix (mirrors config.toml's [[packages]]).
  EOT
  type = list(object({
    org         = string
    repo_prefix = optional(string, "")
    packages    = optional(list(string), [])
  }))
  default = [
    {
      org         = "co-cddo"
      repo_prefix = "gds-idea-pkg-"
      packages = [
        "gds-idea-app-auth",
        "gds-idea-app-kit",
        "gds-idea-llmbo",
        "gds-idea-box2.0",
        "gds-idea-gh-kit",
        "gds-idea-cdk-constructs-new",
      ]
    },
    {
      org         = "gds-dtx"
      repo_prefix = "gds-idea-pkg-"
      packages    = []
    },
  ]
}
