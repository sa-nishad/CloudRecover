# PROPOSED AND UNTESTED. Scheduled backups with cross-region copies for the
# CloudRecover database. See docs/backup-freshness-and-retention.md and issue #6.
#
# The values below are common baselines, not measured requirements:
#   - daily recovery point at 03:00 UTC, kept 7 days
#   - weekly recovery point on Sunday, kept 35 days, for problems found late
#   - every recovery point is also copied to the recovery region (eu-west-2)
#   - a MAX_SNAPSHOT_AGE_HOURS of 26 fits a daily schedule plus a 2 hour margin
#     (set it as a repository variable; this file does not set it)
#
# Not yet wired up: dr-failover.yml still copies a snapshot from the primary
# region at failover time. It should be changed to prefer the newest copy that
# already exists in the recovery region, otherwise these copies are not used.

variable "backup_daily_retention_days" {
  description = "Days to keep daily recovery points, in both regions."
  type        = number
  default     = 7
}

variable "backup_weekly_retention_days" {
  description = "Days to keep weekly recovery points, in both regions."
  type        = number
  default     = 35
}

variable "backup_alert_email" {
  description = "Email address for backup alerts. Leave null to create the topic without a subscriber."
  type        = string
  default     = null
}

data "aws_db_instance" "primary" {
  db_instance_identifier = module.database.db_instance_identifier
}

resource "aws_backup_vault" "primary" {
  name = "${var.project}-${var.environment}-primary"
}

resource "aws_backup_vault" "recovery" {
  provider = aws.recovery
  name     = "${var.project}-${var.environment}-recovery"
}

resource "aws_backup_plan" "database" {
  name = "${var.project}-${var.environment}-database"

  rule {
    rule_name         = "daily"
    target_vault_name = aws_backup_vault.primary.name
    schedule          = "cron(0 3 * * ? *)"

    lifecycle {
      delete_after = var.backup_daily_retention_days
    }

    copy_action {
      destination_vault_arn = aws_backup_vault.recovery.arn

      lifecycle {
        delete_after = var.backup_daily_retention_days
      }
    }
  }

  rule {
    rule_name         = "weekly"
    target_vault_name = aws_backup_vault.primary.name
    schedule          = "cron(0 4 ? * SUN *)"

    lifecycle {
      delete_after = var.backup_weekly_retention_days
    }

    copy_action {
      destination_vault_arn = aws_backup_vault.recovery.arn

      lifecycle {
        delete_after = var.backup_weekly_retention_days
      }
    }
  }
}

data "aws_iam_policy_document" "backup_assume" {
  statement {
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["backup.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "backup" {
  name               = "${var.project}-${var.environment}-backup"
  assume_role_policy = data.aws_iam_policy_document.backup_assume.json
}

resource "aws_iam_role_policy_attachment" "backup" {
  role       = aws_iam_role.backup.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSBackupServiceRolePolicyForBackup"
}

resource "aws_backup_selection" "database" {
  name         = "database"
  plan_id      = aws_backup_plan.database.id
  iam_role_arn = aws_iam_role.backup.arn
  resources    = [data.aws_db_instance.primary.db_instance_arn]
}

# Alerts. SNS topics and alarms must be in the same region as their sender, so
# these cover the primary region only. A matching check for the recovery region
# still needs its own topic there.

resource "aws_sns_topic" "backup_alerts" {
  name = "${var.project}-${var.environment}-backup-alerts"
}

data "aws_iam_policy_document" "backup_alerts" {
  statement {
    actions   = ["SNS:Publish"]
    resources = [aws_sns_topic.backup_alerts.arn]

    principals {
      type        = "Service"
      identifiers = ["backup.amazonaws.com"]
    }
  }
}

resource "aws_sns_topic_policy" "backup_alerts" {
  arn    = aws_sns_topic.backup_alerts.arn
  policy = data.aws_iam_policy_document.backup_alerts.json
}

resource "aws_sns_topic_subscription" "backup_alerts_email" {
  count     = var.backup_alert_email == null ? 0 : 1
  topic_arn = aws_sns_topic.backup_alerts.arn
  protocol  = "email"
  endpoint  = var.backup_alert_email
}

resource "aws_backup_vault_notifications" "primary" {
  backup_vault_name   = aws_backup_vault.primary.name
  sns_topic_arn       = aws_sns_topic.backup_alerts.arn
  backup_vault_events = ["BACKUP_JOB_FAILED", "COPY_JOB_FAILED"]
}

# Fires when no backup job has completed in the last 26 hours. Missing data
# counts as breaching, so a silent failure also alarms. Confirm that the
# AWS/Backup metric appears in this account before relying on it.
resource "aws_cloudwatch_metric_alarm" "backup_stale" {
  alarm_name          = "${var.project}-${var.environment}-backup-stale"
  alarm_description   = "No completed database backup in the last 26 hours."
  namespace           = "AWS/Backup"
  metric_name         = "NumberOfBackupJobsCompleted"
  statistic           = "Sum"
  period              = 3600
  evaluation_periods  = 26
  datapoints_to_alarm = 26
  threshold           = 1
  comparison_operator = "LessThanThreshold"
  treat_missing_data  = "breaching"
  alarm_actions       = [aws_sns_topic.backup_alerts.arn]
}
