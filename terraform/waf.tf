#
# Optional AWS WAF on the load balancer (README section 14.1). waf_mode = "count" first: every
# rule only logs what it would have blocked, so you can check Liferay's own traffic (admin pages,
# rich-text editors, uploads) isn't caught before switching to "block".
#

locals {
  waf   = var.waf_mode != "off"
  block = var.waf_mode == "block"

  # Common rule set rules that legitimate Liferay requests are known to trip. They stay in count
  # mode even with waf_mode = "block": bodies over 8 KB (uploads, large forms, JSON web services)
  # and HTML in request bodies (web content and blog editors).
  waf_common_rules_count_only = ["SizeRestrictions_BODY", "CrossSiteScripting_BODY"]

  waf_managed_rule_groups = [
    { name = "AWSManagedRulesAmazonIpReputationList", priority = 10 },
    { name = "AWSManagedRulesKnownBadInputsRuleSet", priority = 20 },
    { name = "AWSManagedRulesCommonRuleSet", priority = 30 },
  ]
}

resource "aws_wafv2_web_acl" "main" {
  count = local.waf ? 1 : 0

  name  = var.name
  scope = "REGIONAL"

  default_action {
    allow {}
  }

  # Too many requests from one IP address in 5 minutes.
  rule {
    name     = "rate-limit-per-ip"
    priority = 0

    action {
      dynamic "block" {
        for_each = local.block ? [1] : []
        content {}
      }
      dynamic "count" {
        for_each = local.block ? [] : [1]
        content {}
      }
    }

    statement {
      rate_based_statement {
        limit                 = var.waf_rate_limit
        aggregate_key_type    = "IP"
        evaluation_window_sec = 300
      }
    }

    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name                = "${var.name}-rate-limit-per-ip"
      sampled_requests_enabled   = true
    }
  }

  dynamic "rule" {
    for_each = local.waf_managed_rule_groups

    content {
      name     = rule.value.name
      priority = rule.value.priority

      # none: the group's own actions apply (block). count: every match is only counted.
      override_action {
        dynamic "none" {
          for_each = local.block ? [1] : []
          content {}
        }
        dynamic "count" {
          for_each = local.block ? [] : [1]
          content {}
        }
      }

      statement {
        managed_rule_group_statement {
          vendor_name = "AWS"
          name        = rule.value.name

          dynamic "rule_action_override" {
            for_each = rule.value.name == "AWSManagedRulesCommonRuleSet" ? local.waf_common_rules_count_only : []

            content {
              name = rule_action_override.value
              action_to_use {
                count {}
              }
            }
          }
        }
      }

      visibility_config {
        cloudwatch_metrics_enabled = true
        metric_name                = "${var.name}-${rule.value.name}"
        sampled_requests_enabled   = true
      }
    }
  }

  visibility_config {
    cloudwatch_metrics_enabled = true
    metric_name                = var.name
    sampled_requests_enabled   = true
  }
}

resource "aws_wafv2_web_acl_association" "alb" {
  count = local.waf ? 1 : 0

  resource_arn = aws_lb.main.arn
  web_acl_arn  = aws_wafv2_web_acl.main[0].arn
}

# WAF requires the log group name to start with aws-waf-logs-.
resource "aws_cloudwatch_log_group" "waf" {
  count = local.waf ? 1 : 0

  name              = "aws-waf-logs-${var.name}"
  retention_in_days = 30
}

# Session cookies and authorization headers are redacted from the logs.
resource "aws_wafv2_web_acl_logging_configuration" "main" {
  count = local.waf ? 1 : 0

  resource_arn            = aws_wafv2_web_acl.main[0].arn
  log_destination_configs = [aws_cloudwatch_log_group.waf[0].arn]

  redacted_fields {
    single_header {
      name = "cookie"
    }
  }

  redacted_fields {
    single_header {
      name = "authorization"
    }
  }
}
