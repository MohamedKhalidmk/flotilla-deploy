terraform {
  required_version = ">= 1.6"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.80"
    }
  }
  # State stays local (aws/terraform/terraform.tfstate, gitignored). It holds no secret: the HF token
  # lives only in SSM Parameter Store, put there by `make secrets`, never through Terraform.
}

provider "aws" {
  region = var.region
  default_tags {
    tags = {
      Project = var.project
    }
  }
}
