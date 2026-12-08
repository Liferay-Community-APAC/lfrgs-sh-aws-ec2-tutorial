#
# Optional CloudWatch Logs (enable_cloudwatch_logs, README section 14.1). Terraform creates the log
# groups, so their retention is set and terraform destroy removes them. The instances only write:
# containers through Docker's awslogs driver (host/docker/compose.cloudwatch.yaml), files and
# memory/disk metrics through the CloudWatch agent (bootstrap.sh, render-config.sh).
#

locals {
  log_group_prefix = "/${var.name}"
  log_groups       = var.enable_cloudwatch_logs ? toset(["liferay", "elasticsearch", "postgres", "bootstrap"]) : toset([])
}

resource "aws_cloudwatch_log_group" "stack" {
  for_each = local.log_groups

  name              = "${local.log_group_prefix}/${each.key}"
  retention_in_days = var.log_retention_days
}

resource "aws_iam_role_policy" "instance_logs" {
  count = var.enable_cloudwatch_logs ? 1 : 0

  name = "cloudwatch-logs"
  role = aws_iam_role.instance.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "WriteStackLogs"
        Effect = "Allow"
        Action = ["logs:CreateLogStream", "logs:PutLogEvents", "logs:DescribeLogStreams"]
        Resource = [
          "arn:aws:logs:${var.region}:${local.account_id}:log-group:${local.log_group_prefix}/*",
          "arn:aws:logs:${var.region}:${local.account_id}:log-group:${local.log_group_prefix}/*:log-stream:*",
        ]
      },
      {
        Sid      = "AgentMetrics"
        Effect   = "Allow"
        Action   = "cloudwatch:PutMetricData"
        Resource = "*"
        Condition = {
          StringEquals = { "cloudwatch:namespace" = "CWAgent" }
        }
      },
    ]
  })
}
