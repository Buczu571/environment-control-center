
terraform {
  required_version = ">= 1.6.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }
}

provider "aws" {
  region  = "eu-north-1"
  profile = "dev-profile"
}

locals {
  environments = ["dev", "stage", "prod"]
}

resource "aws_s3_bucket" "environment" {
  for_each = toset(local.environments)

  bucket = "environment-control-${each.key}-t5-15-5712"

  tags = {
    Project     = "T5-15"
    Environment = each.key
    ManagedBy   = "Terraform"
  }
}

resource "aws_s3_bucket_versioning" "environment" {
  for_each = aws_s3_bucket.environment

  bucket = each.value.id

  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_public_access_block" "environment" {
  for_each = aws_s3_bucket.environment

  bucket = each.value.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_abac" "environment" {
  for_each = aws_s3_bucket.environment

  bucket = each.value.id

  abac_status {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "environment" {
  for_each = aws_s3_bucket.environment

  bucket = each.value.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm     = "aws:kms"
      kms_master_key_id = aws_kms_key.environment[each.key].arn
    }

    bucket_key_enabled = true
  }
}
