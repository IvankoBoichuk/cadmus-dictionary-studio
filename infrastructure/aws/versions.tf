terraform {
  required_version = ">= 1.10.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
  }

  # Local state by default. State contains generated Redis/DB passwords, so
  # never commit it. For shared state, copy backend.tf.example to backend.tf.
}

provider "aws" {
  region = var.region

  default_tags {
    tags = {
      Project     = "Cadmus"
      Environment = var.environment
      Owner       = var.owner
      ManagedBy   = "terraform"
    }
  }
}

data "aws_caller_identity" "current" {}

locals {
  name       = "${var.project}-${var.environment}"
  account_id = data.aws_caller_identity.current.account_id
  azs        = slice(var.availability_zones, 0, 2)

  https_enabled  = var.domain_name != ""
  public_web_url = local.https_enabled ? "https://${var.domain_name}" : "http://${aws_lb.main.dns_name}"
}
