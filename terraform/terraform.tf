terraform {
  required_version = ">= 1.13"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "6.57.1"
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