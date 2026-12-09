terraform {
  required_version = ">= 1.13"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "6.57.1"
    }
    # Used by the Terraform-native index (index_*.tf) - see
    # index_providers.tf for the provider configuration blocks and
    # rationale. A module may only have one required_providers block, so
    # these live here rather than in index_providers.tf.
    github = {
      source  = "integrations/github"
      version = "~> 6.0"
    }
    toml = {
      source  = "Tobotimus/toml"
      version = "~> 0.3"
    }
    local = {
      source  = "hashicorp/local"
      version = "~> 2.5"
    }
  }
  backend "s3" {
    bucket = "gds-idea-aws-workspaces-tfstate"
    key    = "gds-idea-pypi.tfstate"
    region = "eu-west-2"

    use_lockfile = true
    encrypt      = true
  }

}

provider "aws" {
  allowed_account_ids = [local.aws_account]
  region              = var.aws_region

  assume_role {
    role_arn = local.provider_env_role
  }

  default_tags {
    tags = {
      Environment = local.env
      ManagedBy   = "terraform"
      Repository  = var.repository_name
      Name        = "${local.default_resource_name}_${local.env}"
      AppName     = "gds-idea-pypi-index"
    }
  }
}

provider "aws" {
  allowed_account_ids = [local.aws_account]
  region              = "us-east-1"


  assume_role {
    role_arn = local.provider_env_role
  }


  default_tags {
    tags = {
      Environment = local.env
      ManagedBy   = "terraform"
      Repository  = var.repository_name
      Name        = "${local.default_resource_name}_${local.env}"
      AppName     = "gds-idea-pypi-index"
    }
  }

  alias = "us-east-1"
}
