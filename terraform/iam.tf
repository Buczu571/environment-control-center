data "aws_caller_identity" "current" {}

variable "trusted_iam_user_name" {
  description = "IAM user allowed to assume the environment demo roles."
  type        = string
  default     = "admin"
}

variable "github_repository" {
  description = "GitHub repository in OWNER/REPO form allowed to publish environment artifacts through GitHub Actions OIDC. Leave empty to disable the GitHub trust until the repository is known."
  type        = string
  default     = ""

  validation {
    condition     = var.github_repository == "" || can(regex("^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$", var.github_repository))
    error_message = "github_repository must be empty or use OWNER/REPO format."
  }
}

variable "github_owner_id" {
  description = "Numeric GitHub owner ID, required with github_repository_id when the repository uses immutable GitHub OIDC subject claims."
  type        = string
  default     = ""

  validation {
    condition     = var.github_owner_id == "" || can(regex("^[0-9]+$", var.github_owner_id))
    error_message = "github_owner_id must be empty or a numeric GitHub owner ID."
  }
}

variable "github_repository_id" {
  description = "Numeric GitHub repository ID, required with github_owner_id when immutable GitHub OIDC subject claims are enabled."
  type        = string
  default     = ""

  validation {
    condition     = var.github_repository_id == "" || can(regex("^[0-9]+$", var.github_repository_id))
    error_message = "github_repository_id must be empty or a numeric GitHub repository ID."
  }
}

locals {
  github_owner_name        = var.github_repository == "" ? "" : split("/", var.github_repository)[0]
  github_repository_name   = var.github_repository == "" ? "" : split("/", var.github_repository)[1]
  github_oidc_subject_root = var.github_owner_id != "" && var.github_repository_id != "" ? "repo:${local.github_owner_name}@${var.github_owner_id}/${local.github_repository_name}@${var.github_repository_id}" : "repo:${var.github_repository}"
}

locals {
  # The principal's Environment tag selects the matching bucket name. The
  # bucket resource tag is checked for bucket-level operations as well.
  environment_s3_policy = {
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "ListMatchingEnvironmentBucket"
        Effect   = "Allow"
        Action   = ["s3:ListBucket", "s3:GetBucketLocation", "s3:GetBucketVersioning"]
        Resource = "arn:aws:s3:::environment-control-$${aws:PrincipalTag/Environment}-t5-15-5712"
        Condition = {
          StringEquals = {
            "aws:ResourceTag/Environment" = "$${aws:PrincipalTag/Environment}"
          }
        }
      },
      {
        Sid      = "ReadAndWriteMatchingEnvironmentObjects"
        Effect   = "Allow"
        Action   = ["s3:GetObject", "s3:PutObject"]
        Resource = "arn:aws:s3:::environment-control-$${aws:PrincipalTag/Environment}-t5-15-5712/*"
      },
      {
        Sid      = "UseMatchingEnvironmentKmsKey"
        Effect   = "Allow"
        Action   = ["kms:DescribeKey", "kms:Encrypt", "kms:Decrypt", "kms:GenerateDataKey"]
        Resource = "arn:aws:kms:eu-north-1:${data.aws_caller_identity.current.account_id}:key/*"
        Condition = {
          StringEquals = {
            "aws:ResourceTag/Environment" = "$${aws:PrincipalTag/Environment}"
          }
        }
      }
    ]
  }
}

resource "aws_iam_policy" "environment_permission_boundary" {
  name        = "environment-control-environment-boundary"
  description = "Maximum S3 permissions for environment-specific roles, selected by Environment tag."
  policy      = jsonencode(local.environment_s3_policy)

  tags = {
    Project   = "T5-15"
    ManagedBy = "Terraform"
    Purpose   = "PermissionBoundary"
  }
}

resource "aws_iam_policy" "environment_s3_access" {
  name        = "environment-control-environment-s3-access"
  description = "Allows each environment role to use only its matching tagged S3 bucket."
  policy      = jsonencode(local.environment_s3_policy)

  tags = {
    Project   = "T5-15"
    ManagedBy = "Terraform"
  }
}

resource "aws_iam_openid_connect_provider" "github_actions" {
  count = var.github_repository == "" ? 0 : 1

  url            = "https://token.actions.githubusercontent.com"
  client_id_list = ["sts.amazonaws.com"]

  tags = {
    Project   = "T5-15"
    ManagedBy = "Terraform"
    Purpose   = "GitHubActionsOIDC"
  }
}

resource "aws_iam_role" "environment" {
  for_each = toset(local.environments)

  name                 = "environment-control-${each.key}-role"
  description          = "Demo role limited to the ${each.key} environment bucket."
  permissions_boundary = aws_iam_policy.environment_permission_boundary.arn

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = concat(
      [{
        Sid       = "AllowConfiguredDemoOperator"
        Effect    = "Allow"
        Principal = { AWS = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:user/${var.trusted_iam_user_name}" }
        Action    = "sts:AssumeRole"
      }],
      var.github_repository == "" ? [] : [{
        Sid       = "AllowGitHubActionsForEnvironment"
        Effect    = "Allow"
        Principal = { Federated = aws_iam_openid_connect_provider.github_actions[0].arn }
        Action    = "sts:AssumeRoleWithWebIdentity"
        Condition = {
          StringEquals = {
            "token.actions.githubusercontent.com:aud" = "sts.amazonaws.com"
            "token.actions.githubusercontent.com:sub" = "${local.github_oidc_subject_root}:environment:${each.key}"
          }
        }
      }]
    )
  })

  tags = {
    Project     = "T5-15"
    Environment = each.key
    ManagedBy   = "Terraform"
  }
}

resource "aws_iam_role_policy_attachment" "environment_s3_access" {
  for_each = aws_iam_role.environment

  role       = each.value.name
  policy_arn = aws_iam_policy.environment_s3_access.arn
}

output "environment_role_arns" {
  description = "Role ARNs to assume for environment isolation demonstrations."
  value       = { for environment, role in aws_iam_role.environment : environment => role.arn }
}

output "github_actions_oidc_provider_arn" {
  description = "GitHub Actions OIDC provider ARN, or null until github_repository is configured."
  value       = var.github_repository == "" ? null : aws_iam_openid_connect_provider.github_actions[0].arn
}

output "environment_permission_boundary_arn" {
  description = "Shared permission boundary attached to all environment roles."
  value       = aws_iam_policy.environment_permission_boundary.arn
}

output "environment_kms_key_arns" {
  description = "KMS key ARNs for dev, stage, and prod."
  value       = { for environment, key in aws_kms_key.environment : environment => key.arn }
}

output "environment_kms_aliases" {
  description = "KMS aliases for each environment."
  value       = { for environment, alias in aws_kms_alias.environment : environment => alias.name }
}
