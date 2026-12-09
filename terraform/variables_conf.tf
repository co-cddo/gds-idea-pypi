variable "repository_name" {
  description = "Repository name"
  type        = string
  default     = "gds-idea-pypi"
}

variable "default_resource_name" {
  description = "Default resource name"
  type        = string
  default     = null
}

variable "command" {
  description = "Command that have been used to execute terraform"
  type        = string
  default     = "plan"
  validation {
    condition     = contains(["plan", "apply"], var.command)
    error_message = "two commands are valid: plan or apply"
  }
}

variable "role_name_to_be_assumed" {
  description = "Role name to be assumed"
  type        = map(string)
  default = {
    "plan"  = "GitActionsDeploymentPlanWorkspacesTF"
    "apply" = "GitActionsDeploymentWorkspacesTF"
  }
}

variable "aws_region" {
  description = "Infrastructure AWS region"
  type        = string
  default     = "eu-west-2"
}

variable "aws_account_numbers" {
  description = "AWS accounts numbers"
  type        = map(any)
  default = {
    "development" = "992382722318"
    "production"  = "588077357019"
  }
}

locals {
  env                   = contains(["development", "production"], terraform.workspace) ? terraform.workspace : "development"
  aws_account           = var.aws_account_numbers[local.env]
  provider_env_role     = "arn:aws:iam::${local.aws_account}:role/${var.role_name_to_be_assumed[var.command]}"
  default_resource_name = coalesce(var.default_resource_name, var.repository_name)
}
