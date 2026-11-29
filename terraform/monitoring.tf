provider "aws" {
  alias   = "global_services"
  region  = "us-east-1"
  profile = "dev-profile"
}

locals {
  monitoring_metric_namespace = "EnvironmentControlCenter/Security"
  s3_security_events = [
    "PutBucketPolicy",
    "DeleteBucketPolicy",
    "PutPublicAccessBlock",
    "DeletePublicAccessBlock",
    "PutBucketVersioning",
    "PutBucketEncryption",
    "PutBucketAbac",
    "PutBucketOwnershipControls"
  ]
  kms_security_events = [
    "PutKeyPolicy",
    "DisableKey",
    "EnableKey",
    "ScheduleKeyDeletion",
    "CancelKeyDeletion",
    "DisableKeyRotation",
    "EnableKeyRotation",
    "TagResource",
    "UntagResource"
  ]
  iam_security_events = [
    "CreateRole",
    "DeleteRole",
    "UpdateRole",
    "UpdateAssumeRolePolicy",
    "AttachRolePolicy",
    "DetachRolePolicy",
    "PutRolePolicy",
    "DeleteRolePolicy",
    "PutRolePermissionsBoundary",
    "DeleteRolePermissionsBoundary",
    "TagRole",
    "UntagRole"
  ]
}

# Reuse the already existing prod bucket because the account SCP blocks
# s3:CreateBucket. Audit records are kept under a separate prefix.
resource "aws_s3_bucket_policy" "cloudtrail_audit" {
  bucket = aws_s3_bucket.environment["prod"].id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid       = "CloudTrailCheckBucketAcl"
        Effect    = "Allow"
        Principal = { Service = "cloudtrail.amazonaws.com" }
        Action    = "s3:GetBucketAcl"
        Resource  = aws_s3_bucket.environment["prod"].arn
        Condition = {
          StringEquals = { "aws:SourceArn" = "arn:aws:cloudtrail:eu-north-1:${data.aws_caller_identity.current.account_id}:trail/environment-control-center-audit" }
        }
      },
      {
        Sid       = "CloudTrailWriteAuditLogs"
        Effect    = "Allow"
        Principal = { Service = "cloudtrail.amazonaws.com" }
        Action    = "s3:PutObject"
        Resource  = "${aws_s3_bucket.environment["prod"].arn}/cloudtrail/AWSLogs/${data.aws_caller_identity.current.account_id}/*"
        Condition = {
          StringEquals = {
            "s3:x-amz-acl"  = "bucket-owner-full-control"
            "aws:SourceArn" = "arn:aws:cloudtrail:eu-north-1:${data.aws_caller_identity.current.account_id}:trail/environment-control-center-audit"
          }
        }
      }
    ]
  })
}

resource "aws_cloudtrail" "audit" {
  name                          = "environment-control-center-audit"
  s3_bucket_name                = aws_s3_bucket.environment["prod"].id
  s3_key_prefix                 = "cloudtrail"
  kms_key_id                    = aws_kms_key.environment["prod"].arn
  enable_logging                = true
  enable_log_file_validation    = true
  is_multi_region_trail         = true
  include_global_service_events = true
  cloud_watch_logs_group_arn    = "${aws_cloudwatch_log_group.audit_events.arn}:*"
  cloud_watch_logs_role_arn     = aws_iam_role.cloudtrail_to_cloudwatch.arn
  depends_on                    = [aws_s3_bucket_policy.cloudtrail_audit]

  event_selector {
    read_write_type           = "All"
    include_management_events = true
  }

  tags = {
    Project     = "T5-15"
    ManagedBy   = "Terraform"
    Environment = "shared"
  }
}

resource "aws_cloudwatch_log_group" "audit_events" {
  name              = "/environment-control-center/audit-events"
  retention_in_days = 30
  tags = {
    Project   = "T5-15"
    ManagedBy = "Terraform"
    Purpose   = "CloudTrailManagementEvents"
  }
}

resource "aws_iam_role" "cloudtrail_to_cloudwatch" {
  name = "environment-control-center-cloudtrail-logs-role"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "cloudtrail.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
  tags = {
    Project   = "T5-15"
    ManagedBy = "Terraform"
  }
}

resource "aws_iam_role_policy" "cloudtrail_to_cloudwatch" {
  name = "environment-control-center-cloudtrail-logs"
  role = aws_iam_role.cloudtrail_to_cloudwatch.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["logs:CreateLogStream", "logs:PutLogEvents"]
      Resource = "${aws_cloudwatch_log_group.audit_events.arn}:*"
    }]
  })
}

resource "aws_cloudwatch_log_group" "resource_events" {
  for_each          = toset(local.environments)
  name              = "/environment-control-center/${each.key}/resource-events"
  retention_in_days = 30

  tags = {
    Project     = "T5-15"
    Environment = each.key
    ManagedBy   = "Terraform"
  }
}

resource "aws_cloudwatch_event_rule" "s3_security_changes" {
  for_each    = toset(local.environments)
  name        = "environment-control-${each.key}-s3-security-changes"
  description = "Detects security-sensitive changes to the ${each.key} environment bucket."
  event_pattern = jsonencode({
    source        = ["aws.s3"]
    "detail-type" = ["AWS API Call via CloudTrail"]
    detail = {
      eventSource = ["s3.amazonaws.com"]
      eventName   = local.s3_security_events
      requestParameters = {
        bucketName = [aws_s3_bucket.environment[each.key].id]
      }
    }
  })
}

resource "aws_cloudwatch_event_rule" "kms_security_changes" {
  for_each    = toset(local.environments)
  name        = "environment-control-${each.key}-kms-security-changes"
  description = "Detects security-sensitive changes to the ${each.key} KMS key."
  event_pattern = jsonencode({
    source        = ["aws.kms"]
    "detail-type" = ["AWS API Call via CloudTrail"]
    resources     = [aws_kms_key.environment[each.key].arn]
    detail = {
      eventSource = ["kms.amazonaws.com"]
      eventName   = local.kms_security_events
    }
  })
}

resource "aws_cloudwatch_event_rule" "s3_tag_changes" {
  for_each    = toset(local.environments)
  name        = "environment-control-${each.key}-s3-tag-changes"
  description = "Detects tag changes to the ${each.key} ABAC-enabled bucket."
  event_pattern = jsonencode({
    source        = ["aws.s3"]
    "detail-type" = ["AWS API Call via CloudTrail"]
    resources     = [aws_s3_bucket.environment[each.key].arn]
    detail = {
      eventSource = ["s3.amazonaws.com"]
      eventName   = ["TagResource", "UntagResource"]
    }
  })
}

resource "aws_cloudwatch_event_rule" "kms_access_denied" {
  for_each    = toset(local.environments)
  name        = "environment-control-${each.key}-kms-access-denied"
  description = "Detects denied cryptographic access against the ${each.key} key."
  event_pattern = jsonencode({
    source        = ["aws.kms"]
    "detail-type" = ["AWS API Call via CloudTrail"]
    resources     = [aws_kms_key.environment[each.key].arn]
    detail = {
      eventSource = ["kms.amazonaws.com"]
      eventName   = ["GenerateDataKey", "Encrypt", "Decrypt", "DescribeKey"]
      errorCode   = [{ prefix = "AccessDenied" }]
    }
  })
}

resource "aws_cloudwatch_log_resource_policy" "resource_events" {
  policy_name = "environment-control-center-resource-events"
  policy_document = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "EventBridgeWriteResourceEvents"
      Effect    = "Allow"
      Principal = { Service = "events.amazonaws.com" }
      Action    = ["logs:CreateLogStream", "logs:PutLogEvents"]
      Resource  = "arn:aws:logs:eu-north-1:${data.aws_caller_identity.current.account_id}:log-group:/environment-control-center/*:*"
      Condition = { ArnLike = { "aws:SourceArn" = "arn:aws:events:eu-north-1:${data.aws_caller_identity.current.account_id}:rule/environment-control-*" } }
    }]
  })
}

resource "aws_cloudwatch_event_target" "s3_security_changes" {
  for_each   = toset(local.environments)
  rule       = aws_cloudwatch_event_rule.s3_security_changes[each.key].name
  target_id  = "send-to-cloudwatch-logs"
  arn        = aws_cloudwatch_log_group.resource_events[each.key].arn
  depends_on = [aws_cloudwatch_log_resource_policy.resource_events]
}

resource "aws_cloudwatch_event_target" "s3_tag_changes" {
  for_each   = toset(local.environments)
  rule       = aws_cloudwatch_event_rule.s3_tag_changes[each.key].name
  target_id  = "send-to-cloudwatch-logs"
  arn        = aws_cloudwatch_log_group.resource_events[each.key].arn
  depends_on = [aws_cloudwatch_log_resource_policy.resource_events]
}

resource "aws_cloudwatch_event_target" "kms_security_changes" {
  for_each   = toset(local.environments)
  rule       = aws_cloudwatch_event_rule.kms_security_changes[each.key].name
  target_id  = "send-to-cloudwatch-logs"
  arn        = aws_cloudwatch_log_group.resource_events[each.key].arn
  depends_on = [aws_cloudwatch_log_resource_policy.resource_events]
}

resource "aws_cloudwatch_event_target" "kms_access_denied" {
  for_each   = toset(local.environments)
  rule       = aws_cloudwatch_event_rule.kms_access_denied[each.key].name
  target_id  = "send-to-cloudwatch-logs"
  arn        = aws_cloudwatch_log_group.resource_events[each.key].arn
  depends_on = [aws_cloudwatch_log_resource_policy.resource_events]
}

resource "aws_cloudwatch_log_metric_filter" "resource_changes" {
  for_each       = toset(local.environments)
  name           = "${each.key}-resource-security-changes"
  log_group_name = aws_cloudwatch_log_group.resource_events[each.key].name
  pattern        = "{ $.detail.eventName = * }"
  metric_transformation {
    name      = "ResourceSecurityChanges-${each.key}"
    namespace = local.monitoring_metric_namespace
    value     = "1"
  }
}

resource "aws_cloudwatch_log_metric_filter" "resource_access_denied" {
  for_each       = toset(local.environments)
  name           = "${each.key}-resource-access-denied"
  log_group_name = aws_cloudwatch_log_group.resource_events[each.key].name
  pattern        = "{ $.detail.errorCode = \"AccessDenied\" || $.detail.errorCode = \"AccessDeniedException\" }"
  metric_transformation {
    name      = "AccessDeniedAttempts-${each.key}"
    namespace = local.monitoring_metric_namespace
    value     = "1"
  }
}

resource "aws_cloudwatch_log_metric_filter" "iam_changes" {
  for_each       = toset(local.environments)
  name           = "${each.key}-iam-security-changes"
  log_group_name = aws_cloudwatch_log_group.audit_events.name
  pattern        = "{ $.eventSource = \"iam.amazonaws.com\" && (${join(" || ", [for event in local.iam_security_events : "$.eventName = \"${event}\""])}) && $.requestParameters.roleName = \"${aws_iam_role.environment[each.key].name}\" }"
  metric_transformation {
    name      = "IamSecurityChanges-${each.key}"
    namespace = local.monitoring_metric_namespace
    value     = "1"
  }
}

resource "aws_cloudwatch_log_metric_filter" "iam_access_denied" {
  for_each       = toset(local.environments)
  name           = "${each.key}-iam-access-denied"
  log_group_name = aws_cloudwatch_log_group.audit_events.name
  pattern        = "{ $.eventSource = \"iam.amazonaws.com\" && ($.errorCode = \"AccessDenied\" || $.errorCode = \"AccessDeniedException\") && $.requestParameters.roleName = \"${aws_iam_role.environment[each.key].name}\" }"
  metric_transformation {
    name      = "IamAccessDeniedAttempts-${each.key}"
    namespace = local.monitoring_metric_namespace
    value     = "1"
  }
}

resource "aws_cloudwatch_metric_alarm" "resource_changes" {
  for_each            = toset(local.environments)
  alarm_name          = "environment-control-${each.key}-resource-security-change"
  alarm_description   = "A security-sensitive S3 or KMS change was detected in ${each.key}. Review the CloudWatch log group."
  namespace           = local.monitoring_metric_namespace
  metric_name         = "ResourceSecurityChanges-${each.key}"
  statistic           = "Sum"
  period              = 60
  evaluation_periods  = 1
  threshold           = 1
  comparison_operator = "GreaterThanOrEqualToThreshold"
  treat_missing_data  = "notBreaching"
}

resource "aws_cloudwatch_metric_alarm" "resource_access_denied" {
  for_each            = toset(local.environments)
  alarm_name          = "environment-control-${each.key}-resource-access-denied"
  alarm_description   = "A denied KMS access attempt was detected for ${each.key}. Review the CloudWatch log group."
  namespace           = local.monitoring_metric_namespace
  metric_name         = "AccessDeniedAttempts-${each.key}"
  statistic           = "Sum"
  period              = 60
  evaluation_periods  = 1
  threshold           = 1
  comparison_operator = "GreaterThanOrEqualToThreshold"
  treat_missing_data  = "notBreaching"
}

resource "aws_cloudwatch_metric_alarm" "iam_changes" {
  for_each            = toset(local.environments)
  alarm_name          = "environment-control-${each.key}-iam-security-change"
  alarm_description   = "A security-sensitive IAM role change was detected in ${each.key}. Review the CloudTrail audit log group."
  namespace           = local.monitoring_metric_namespace
  metric_name         = "IamSecurityChanges-${each.key}"
  statistic           = "Sum"
  period              = 60
  evaluation_periods  = 1
  threshold           = 1
  comparison_operator = "GreaterThanOrEqualToThreshold"
  treat_missing_data  = "notBreaching"
}

resource "aws_cloudwatch_metric_alarm" "iam_access_denied" {
  for_each            = toset(local.environments)
  alarm_name          = "environment-control-${each.key}-iam-access-denied"
  alarm_description   = "A denied IAM API call was detected in ${each.key}. Review the CloudTrail audit log group."
  namespace           = local.monitoring_metric_namespace
  metric_name         = "IamAccessDeniedAttempts-${each.key}"
  statistic           = "Sum"
  period              = 60
  evaluation_periods  = 1
  threshold           = 1
  comparison_operator = "GreaterThanOrEqualToThreshold"
  treat_missing_data  = "notBreaching"
}

resource "aws_cloudwatch_dashboard" "environment" {
  for_each       = toset(local.environments)
  dashboard_name = "environment-control-center-${each.key}"
  dashboard_body = jsonencode({
    widgets = [
      {
        type = "metric", x = 0, y = 0, width = 12, height = 6,
        properties = {
          title   = "${each.key}: zmiany zabezpieczeń S3/KMS"
          region  = "eu-north-1", view = "timeSeries", stacked = false, period = 60
          metrics = [[local.monitoring_metric_namespace, "ResourceSecurityChanges-${each.key}", { stat = "Sum", label = "Zmiany S3/KMS" }]]
        }
      },
      {
        type = "metric", x = 12, y = 0, width = 12, height = 6,
        properties = {
          title   = "${each.key}: zmiany IAM"
          region  = "eu-north-1", view = "timeSeries", stacked = false, period = 60
          metrics = [[local.monitoring_metric_namespace, "IamSecurityChanges-${each.key}", { stat = "Sum", label = "Zmiany IAM" }]]
        }
      },
      {
        type = "metric", x = 0, y = 6, width = 12, height = 6,
        properties = {
          title   = "${each.key}: odmowy dostępu KMS"
          region  = "eu-north-1", view = "timeSeries", stacked = false, period = 60
          metrics = [[local.monitoring_metric_namespace, "AccessDeniedAttempts-${each.key}", { stat = "Sum", label = "Odmowy KMS" }]]
        }
      },
      {
        type = "metric", x = 12, y = 6, width = 12, height = 6,
        properties = {
          title   = "${each.key}: odmowy IAM"
          region  = "eu-north-1", view = "timeSeries", stacked = false, period = 60
          metrics = [[local.monitoring_metric_namespace, "IamAccessDeniedAttempts-${each.key}", { stat = "Sum", label = "Odmowy IAM" }]]
        }
      }
    ]
  })
}

output "cloudtrail_audit_arn" {
  description = "Multi-region CloudTrail trail recording management events."
  value       = aws_cloudtrail.audit.arn
}

output "environment_monitoring_dashboards" {
  description = "CloudWatch dashboards for dev, stage, and prod."
  value       = { for environment, dashboard in aws_cloudwatch_dashboard.environment : environment => dashboard.dashboard_name }
}
