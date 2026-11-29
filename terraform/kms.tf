resource "aws_kms_key" "environment" {
  for_each = toset(local.environments)

  description             = "Environment Control Center key for ${each.key}"
  enable_key_rotation     = true
  deletion_window_in_days = 30

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = concat([
      {
        Sid       = "EnableAccountIamDelegation"
        Effect    = "Allow"
        Principal = { AWS = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:root" }
        Action    = "kms:*"
        Resource  = "*"
      },
      {
        Sid       = "AllowOnlyMatchingEnvironmentRole"
        Effect    = "Allow"
        Principal = { AWS = aws_iam_role.environment[each.key].arn }
        Action    = ["kms:DescribeKey", "kms:Encrypt", "kms:Decrypt", "kms:GenerateDataKey"]
        Resource  = "*"
      }
      ], each.key == "prod" ? [{
        Sid       = "AllowCloudTrailToEncryptAuditLogs"
        Effect    = "Allow"
        Principal = { Service = "cloudtrail.amazonaws.com" }
        Action    = ["kms:GenerateDataKey*", "kms:Decrypt", "kms:DescribeKey"]
        Resource  = "*"
        Condition = {
          StringEquals = {
            "aws:SourceAccount" = data.aws_caller_identity.current.account_id
          }
          ArnLike = {
            "aws:SourceArn" = "arn:aws:cloudtrail:*:${data.aws_caller_identity.current.account_id}:trail/environment-control-center-audit"
          }
        }
    }] : [])
  })

  tags = {
    Project     = "T5-15"
    Environment = each.key
    ManagedBy   = "Terraform"
  }
}

resource "aws_kms_alias" "environment" {
  for_each = aws_kms_key.environment

  name          = "alias/environment-control-${each.key}"
  target_key_id = each.value.key_id
}
