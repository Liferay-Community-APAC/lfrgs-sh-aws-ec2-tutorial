#
# Optional CloudWatch alarms to an email address (README section 13): set alarm_email to turn them on.
# They cover what AWS measures without an agent: the load balancer, EC2 status checks and CPU, and
# RDS. Memory and disk use inside the instances come from the CloudWatch agent, so those alarms
# also need enable_cloudwatch_logs.
#

locals {
  alarms = var.alarm_email != ""

  # Every instance gets a status-check alarm, keyed by a name known at plan time.
  monitored_instances = merge(
    { for i in range(local.node_count) : "liferay-${i + 1}" => aws_instance.liferay[i].id },
    local.ha ? { search = aws_instance.search[0].id } : {},
  )
  alarm_instances = local.alarms ? local.monitored_instances : {}
}

resource "aws_sns_topic" "alerts" {
  count = local.alarms ? 1 : 0

  name = "${var.name}-alerts"
}

# CloudWatch alarms in this account may publish, and so may EventBridge (GuardDuty findings).
resource "aws_sns_topic_policy" "alerts" {
  count = local.alarms ? 1 : 0

  arn = aws_sns_topic.alerts[0].arn

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid       = "AccountAndAlarms"
        Effect    = "Allow"
        Principal = { Service = "cloudwatch.amazonaws.com" }
        Action    = "sns:Publish"
        Resource  = aws_sns_topic.alerts[0].arn
        Condition = { StringEquals = { "aws:SourceAccount" = local.account_id } }
      },
      {
        Sid       = "GuardDutyFindings"
        Effect    = "Allow"
        Principal = { Service = "events.amazonaws.com" }
        Action    = "sns:Publish"
        Resource  = aws_sns_topic.alerts[0].arn
        Condition = { StringEquals = { "aws:SourceAccount" = local.account_id } }
      },
      {
        Sid       = "AccountOwner"
        Effect    = "Allow"
        Principal = { AWS = "arn:aws:iam::${local.account_id}:root" }
        Action    = ["sns:Publish", "sns:Subscribe", "sns:GetTopicAttributes", "sns:SetTopicAttributes", "sns:ListSubscriptionsByTopic"]
        Resource  = aws_sns_topic.alerts[0].arn
      },
    ]
  })
}

resource "aws_sns_topic_subscription" "alerts_email" {
  count = local.alarms ? 1 : 0

  topic_arn = aws_sns_topic.alerts[0].arn
  protocol  = "email"
  endpoint  = var.alarm_email
}

#
# Load balancer
#

# No healthy Liferay node at all: users get HTTP 503. The most important alarm.
resource "aws_cloudwatch_metric_alarm" "alb_no_healthy_hosts" {
  count = local.alarms ? 1 : 0

  alarm_name          = "${var.name}-alb-no-healthy-hosts"
  alarm_description   = "No Liferay node passes the load balancer health check: the site is down."
  namespace           = "AWS/ApplicationELB"
  metric_name         = "HealthyHostCount"
  dimensions          = { LoadBalancer = aws_lb.main.arn_suffix, TargetGroup = aws_lb_target_group.liferay.arn_suffix }
  statistic           = "Minimum"
  period              = 60
  evaluation_periods  = 2
  comparison_operator = "LessThanThreshold"
  threshold           = 1
  treat_missing_data  = "breaching"
  alarm_actions       = [aws_sns_topic.alerts[0].arn]
  ok_actions          = [aws_sns_topic.alerts[0].arn]
}

# At least one node failing its health check for 3 minutes (a deploy takes one out briefly).
resource "aws_cloudwatch_metric_alarm" "alb_unhealthy_hosts" {
  count = local.alarms ? 1 : 0

  alarm_name          = "${var.name}-alb-unhealthy-hosts"
  alarm_description   = "A Liferay node has failed the load balancer health check for 3 minutes."
  namespace           = "AWS/ApplicationELB"
  metric_name         = "UnHealthyHostCount"
  dimensions          = { LoadBalancer = aws_lb.main.arn_suffix, TargetGroup = aws_lb_target_group.liferay.arn_suffix }
  statistic           = "Maximum"
  period              = 60
  evaluation_periods  = 3
  comparison_operator = "GreaterThanOrEqualToThreshold"
  threshold           = 1
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_sns_topic.alerts[0].arn]
  ok_actions          = [aws_sns_topic.alerts[0].arn]
}

# 5xx answers from the load balancer itself (502, 503, 504): nodes down, refusing or timing out.
resource "aws_cloudwatch_metric_alarm" "alb_5xx" {
  count = local.alarms ? 1 : 0

  alarm_name          = "${var.name}-alb-5xx"
  alarm_description   = "The load balancer returned 10 or more 5xx errors in 5 minutes."
  namespace           = "AWS/ApplicationELB"
  metric_name         = "HTTPCode_ELB_5XX_Count"
  dimensions          = { LoadBalancer = aws_lb.main.arn_suffix }
  statistic           = "Sum"
  period              = 300
  evaluation_periods  = 1
  comparison_operator = "GreaterThanOrEqualToThreshold"
  threshold           = 10
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_sns_topic.alerts[0].arn]
  ok_actions          = [aws_sns_topic.alerts[0].arn]
}

#
# EC2 instances
#

resource "aws_cloudwatch_metric_alarm" "instance_status" {
  for_each = local.alarm_instances

  alarm_name          = "${var.name}-${each.key}-status-check"
  alarm_description   = "EC2 status check failed on ${each.key} (hardware, network or operating system)."
  namespace           = "AWS/EC2"
  metric_name         = "StatusCheckFailed"
  dimensions          = { InstanceId = each.value }
  statistic           = "Maximum"
  period              = 60
  evaluation_periods  = 2
  comparison_operator = "GreaterThanOrEqualToThreshold"
  threshold           = 1
  treat_missing_data  = "breaching"
  alarm_actions       = [aws_sns_topic.alerts[0].arn]
  ok_actions          = [aws_sns_topic.alerts[0].arn]
}

resource "aws_cloudwatch_metric_alarm" "instance_cpu" {
  for_each = local.alarm_instances

  alarm_name          = "${var.name}-${each.key}-cpu"
  alarm_description   = "CPU above 85% for 15 minutes on ${each.key}."
  namespace           = "AWS/EC2"
  metric_name         = "CPUUtilization"
  dimensions          = { InstanceId = each.value }
  statistic           = "Average"
  period              = 300
  evaluation_periods  = 3
  comparison_operator = "GreaterThanThreshold"
  threshold           = 85
  treat_missing_data  = "missing"
  alarm_actions       = [aws_sns_topic.alerts[0].arn]
  ok_actions          = [aws_sns_topic.alerts[0].arn]
}

# Memory and root disk use, reported by the CloudWatch agent (enable_cloudwatch_logs). In single
# mode the disk also holds the database, the search index and Documents and Media.
resource "aws_cloudwatch_metric_alarm" "instance_memory" {
  for_each = var.enable_cloudwatch_logs ? local.alarm_instances : {}

  alarm_name          = "${var.name}-${each.key}-memory"
  alarm_description   = "Memory use above 90% for 15 minutes on ${each.key}."
  namespace           = "CWAgent"
  metric_name         = "mem_used_percent"
  dimensions          = { InstanceId = each.value }
  statistic           = "Average"
  period              = 300
  evaluation_periods  = 3
  comparison_operator = "GreaterThanThreshold"
  threshold           = 90
  treat_missing_data  = "missing"
  alarm_actions       = [aws_sns_topic.alerts[0].arn]
  ok_actions          = [aws_sns_topic.alerts[0].arn]
}

resource "aws_cloudwatch_metric_alarm" "instance_disk" {
  for_each = var.enable_cloudwatch_logs ? local.alarm_instances : {}

  alarm_name          = "${var.name}-${each.key}-disk"
  alarm_description   = "Root disk above 85% full on ${each.key}."
  namespace           = "CWAgent"
  metric_name         = "disk_used_percent"
  dimensions          = { InstanceId = each.value }
  statistic           = "Maximum"
  period              = 300
  evaluation_periods  = 1
  comparison_operator = "GreaterThanThreshold"
  threshold           = 85
  treat_missing_data  = "missing"
  alarm_actions       = [aws_sns_topic.alerts[0].arn]
  ok_actions          = [aws_sns_topic.alerts[0].arn]
}

#
# RDS (ha mode)
#

resource "aws_cloudwatch_metric_alarm" "rds_cpu" {
  count = local.alarms && local.ha ? 1 : 0

  alarm_name          = "${var.name}-rds-cpu"
  alarm_description   = "RDS CPU above 80% for 15 minutes."
  namespace           = "AWS/RDS"
  metric_name         = "CPUUtilization"
  dimensions          = { DBInstanceIdentifier = aws_db_instance.main[0].identifier }
  statistic           = "Average"
  period              = 300
  evaluation_periods  = 3
  comparison_operator = "GreaterThanThreshold"
  threshold           = 80
  treat_missing_data  = "missing"
  alarm_actions       = [aws_sns_topic.alerts[0].arn]
  ok_actions          = [aws_sns_topic.alerts[0].arn]
}

# Storage autoscaling grows the volume up to max_allocated_storage; this fires if it can't keep up.
resource "aws_cloudwatch_metric_alarm" "rds_free_storage" {
  count = local.alarms && local.ha ? 1 : 0

  alarm_name          = "${var.name}-rds-free-storage"
  alarm_description   = "RDS free storage below 10 GiB."
  namespace           = "AWS/RDS"
  metric_name         = "FreeStorageSpace"
  dimensions          = { DBInstanceIdentifier = aws_db_instance.main[0].identifier }
  statistic           = "Minimum"
  period              = 300
  evaluation_periods  = 1
  comparison_operator = "LessThanThreshold"
  threshold           = 10 * 1024 * 1024 * 1024
  treat_missing_data  = "missing"
  alarm_actions       = [aws_sns_topic.alerts[0].arn]
  ok_actions          = [aws_sns_topic.alerts[0].arn]
}

#
# High and critical GuardDuty findings (severity 7 and above) to the same email address.
#

resource "aws_cloudwatch_event_rule" "guardduty_findings" {
  count = local.alarms && var.enable_guardduty ? 1 : 0

  name        = "${var.name}-guardduty-findings"
  description = "High and critical GuardDuty findings (severity 7 or more)."

  event_pattern = jsonencode({
    source        = ["aws.guardduty"]
    "detail-type" = ["GuardDuty Finding"]
    detail        = { severity = [{ numeric = [">=", 7] }] }
  })
}

resource "aws_cloudwatch_event_target" "guardduty_findings" {
  count = local.alarms && var.enable_guardduty ? 1 : 0

  rule = aws_cloudwatch_event_rule.guardduty_findings[0].name
  arn  = aws_sns_topic.alerts[0].arn
}
