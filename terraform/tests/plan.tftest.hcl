# Plans and "applies" the stack against mocked providers: no AWS account, credentials or cost.
# Covers single (Docker, Tomcat) and HA with HTTPS, the security settings the guide relies on,
# and the variable validations. Run: terraform -chdir=terraform init && terraform -chdir=terraform test

mock_provider "aws" {
  mock_data "aws_caller_identity" { defaults = { account_id = "123456789012" } }
  mock_data "aws_availability_zones" { defaults = { names = ["ap-northeast-1a", "ap-northeast-1c", "ap-northeast-1d"] } }
  mock_data "aws_ssm_parameter" { defaults = { value = "ami-0123456789abcdef0", insecure_value = "ami-0123456789abcdef0" } }
  mock_resource "aws_s3_bucket" { defaults = { bucket = "liferay-poc-artifacts-mock", arn = "arn:aws:s3:::liferay-poc-artifacts-mock" } }
  mock_resource "aws_iam_openid_connect_provider" { defaults = { arn = "arn:aws:iam::123456789012:oidc-provider/token.actions.githubusercontent.com" } }
  mock_resource "aws_iam_role" { defaults = { arn = "arn:aws:iam::123456789012:role/liferay-poc-mock" } }
  mock_resource "aws_ecr_repository" { defaults = { arn = "arn:aws:ecr:ap-northeast-1:123456789012:repository/liferay-poc/dxp-custom", repository_url = "123456789012.dkr.ecr.ap-northeast-1.amazonaws.com/liferay-poc/dxp-custom" } }
  mock_resource "aws_db_instance" { defaults = { address = "db.mock.local", arn = "arn:aws:rds:ap-northeast-1:123456789012:db:mock" } }
  mock_resource "aws_efs_file_system" { defaults = { arn = "arn:aws:elasticfilesystem:ap-northeast-1:123456789012:file-system/fs-mock", dns_name = "fs-mock.efs.local" } }
  mock_resource "aws_instance" { defaults = { private_ip = "10.20.11.10", arn = "arn:aws:ec2:ap-northeast-1:123456789012:instance/i-mock" } }
  mock_resource "aws_lb" { defaults = { arn = "arn:aws:elasticloadbalancing:ap-northeast-1:123456789012:loadbalancer/app/mock/1", dns_name = "mock.elb.amazonaws.com" } }
  mock_resource "aws_lb_target_group" { defaults = { arn = "arn:aws:elasticloadbalancing:ap-northeast-1:123456789012:targetgroup/mock/1" } }
  mock_resource "aws_ssm_parameter" { defaults = { arn = "arn:aws:ssm:ap-northeast-1:123456789012:parameter/liferay-poc/mock" } }
  mock_resource "aws_sns_topic" { defaults = { arn = "arn:aws:sns:ap-northeast-1:123456789012:liferay-poc-alerts" } }
  mock_resource "aws_wafv2_web_acl" { defaults = { arn = "arn:aws:wafv2:ap-northeast-1:123456789012:regional/webacl/liferay-poc/mock" } }
  mock_resource "aws_cloudwatch_log_group" { defaults = { arn = "arn:aws:logs:ap-northeast-1:123456789012:log-group:aws-waf-logs-liferay-poc" } }
}
mock_provider "random" {}

variables {
  region            = "ap-northeast-1"
  name              = "liferay-poc"
  allowed_cidrs     = ["203.0.113.10/32"]
  license_file      = "./tests/fake-license.xml"
  github_repository = "Liferay-Community-APAC/lfrgs-sh-aws-ec2-sample-workspace"
}

run "single_docker" {
  command = apply
  variables {
    deployment_mode = "single"
    liferay_runtime = "docker"
  }
  assert {
    condition     = length(aws_instance.liferay) == 1 && length(aws_instance.search) == 0 && length(aws_db_instance.main) == 0
    error_message = "single mode must create exactly one Liferay instance and no search/RDS"
  }
  assert {
    condition     = alltrue([for i in aws_instance.liferay : i.metadata_options[0].http_tokens == "required"])
    error_message = "IMDSv2 must be required"
  }
  assert {
    condition     = alltrue([for i in aws_instance.liferay : i.root_block_device[0].encrypted])
    error_message = "root volumes must be encrypted"
  }
  assert {
    condition     = aws_vpc_security_group_ingress_rule.liferay_from_alb.referenced_security_group_id == aws_security_group.alb.id && aws_vpc_security_group_ingress_rule.liferay_from_alb.cidr_ipv4 == null
    error_message = "Liferay must accept traffic only from the ALB security group"
  }
  assert {
    condition     = toset([for r in aws_vpc_security_group_ingress_rule.alb_http : r.cidr_ipv4]) == toset(["203.0.113.10/32"])
    error_message = "ALB port 80 must be open only to allowed_cidrs"
  }
  assert {
    condition     = aws_lb.main.drop_invalid_header_fields
    error_message = "the ALB must drop invalid HTTP header fields"
  }
  assert {
    condition     = length(aws_vpc_security_group_ingress_rule.alb_https) == 0 && length(aws_lb_listener.https) == 0
    error_message = "no HTTPS listener without a certificate"
  }
  assert {
    condition     = aws_s3_bucket_public_access_block.artifacts.block_public_acls && aws_s3_bucket_public_access_block.artifacts.block_public_policy && aws_s3_bucket_public_access_block.artifacts.restrict_public_buckets && aws_s3_bucket_public_access_block.artifacts.ignore_public_acls
    error_message = "S3 bucket must block all public access"
  }
  assert {
    condition     = length(aws_s3_object.license) == 1
    error_message = "license must be uploaded when the file exists"
  }
  assert {
    condition     = length(aws_iam_role.github_actions) == 1
    error_message = "GitHub Actions role expected when github_repository is set"
  }
  assert {
    condition     = length(aws_guardduty_detector.main) == 0 && length(aws_cloudtrail.main) == 0 && length(aws_sns_topic.alerts) == 0 && length(aws_cloudwatch_metric_alarm.instance_status) == 0 && length(aws_wafv2_web_acl.main) == 0
    error_message = "GuardDuty, CloudTrail, alarms and WAF must be off by default"
  }
  assert {
    condition     = length(aws_cloudwatch_log_group.stack) == 0 && length(aws_iam_role_policy.instance_logs) == 0 && strcontains(aws_instance.liferay[0].user_data, "CLOUDWATCH_LOGS=false")
    error_message = "CloudWatch Logs must be off by default"
  }
  assert {
    condition     = strcontains(aws_iam_role.github_actions[0].assume_role_policy, "repo:Liferay-Community-APAC/lfrgs-sh-aws-ec2-sample-workspace:")
    error_message = "OIDC trust must be scoped to the workspace repo"
  }
}

run "single_tomcat" {
  command = apply
  variables {
    deployment_mode = "single"
    liferay_runtime = "tomcat"
  }
  assert {
    condition     = length(aws_instance.liferay) == 1
    error_message = "tomcat single mode must plan one instance"
  }
}

run "ha_docker_https" {
  command = apply
  variables {
    deployment_mode            = "ha"
    liferay_runtime            = "docker"
    liferay_node_count         = 3
    acm_certificate_arn        = "arn:aws:acm:ap-northeast-1:123456789012:certificate/mock"
    github_oidc_subject_prefix = "repo:Liferay-Community-APAC@1/lfrgs-sh-aws-ec2-sample-workspace@2"
  }
  assert {
    condition     = length(aws_instance.liferay) == 3 && length(aws_instance.search) == 1
    error_message = "HA must create node_count Liferay nodes and one search node"
  }
  assert {
    condition     = aws_db_instance.main[0].storage_encrypted && aws_db_instance.main[0].multi_az && !aws_db_instance.main[0].publicly_accessible
    error_message = "RDS must be encrypted, Multi-AZ, private"
  }
  assert {
    condition     = length(aws_nat_gateway.main) == 1 && aws_route_table.private[0].route == aws_route_table.private[1].route
    error_message = "by default HA must use one NAT gateway shared by both private route tables"
  }
  assert {
    condition     = aws_efs_file_system.doclib[0].encrypted
    error_message = "EFS must be encrypted"
  }
  assert {
    condition     = length(aws_lb_listener.https) == 1 && aws_lb_listener.https[0].ssl_policy == "ELBSecurityPolicy-TLS13-1-2-2021-06"
    error_message = "HTTPS listener with TLS 1.2+ policy expected"
  }
  assert {
    condition     = strcontains(aws_iam_role.github_actions[0].assume_role_policy, "repo:Liferay-Community-APAC@1/lfrgs-sh-aws-ec2-sample-workspace@2:")
    error_message = "immutable OIDC subject prefix must be used"
  }
}

run "ha_nat_gateway_per_az" {
  command = apply
  variables {
    deployment_mode    = "ha"
    nat_gateway_per_az = true
  }
  assert {
    condition     = length(aws_nat_gateway.main) == 2 && aws_nat_gateway.main[0].subnet_id != aws_nat_gateway.main[1].subnet_id
    error_message = "nat_gateway_per_az must create one NAT gateway in each public subnet"
  }
  assert {
    condition     = alltrue([for i in range(2) : one(aws_route_table.private[i].route).nat_gateway_id == aws_nat_gateway.main[i].id])
    error_message = "each private route table must use the NAT gateway in its own Availability Zone"
  }
}

run "single_no_nat" {
  command = apply
  variables {
    deployment_mode    = "single"
    nat_gateway_per_az = true
  }
  assert {
    condition     = length(aws_nat_gateway.main) == 0 && length(aws_eip.nat) == 0
    error_message = "single mode must not create NAT gateways"
  }
}

run "ha_hardening_all_on" {
  command = apply
  variables {
    deployment_mode   = "ha"
    enable_guardduty  = true
    enable_cloudtrail = true
    alarm_email       = "ops@example.com"
    waf_mode          = "block"
  }
  assert {
    condition     = aws_guardduty_detector.main[0].enable
    error_message = "GuardDuty detector expected"
  }
  assert {
    condition     = aws_cloudtrail.main[0].is_multi_region_trail && aws_cloudtrail.main[0].enable_log_file_validation && aws_cloudtrail.main[0].include_global_service_events
    error_message = "CloudTrail must be multi-region, with log file validation and global service events"
  }
  assert {
    condition     = aws_s3_bucket_public_access_block.cloudtrail[0].block_public_policy && aws_s3_bucket_public_access_block.cloudtrail[0].restrict_public_buckets
    error_message = "the CloudTrail bucket must block public access"
  }
  assert {
    condition     = strcontains(aws_s3_bucket_policy.cloudtrail[0].policy, "trail/liferay-poc") && strcontains(aws_s3_bucket_policy.cloudtrail[0].policy, "aws:SecureTransport")
    error_message = "the CloudTrail bucket policy must be scoped to this trail and require TLS"
  }
  assert {
    condition     = aws_sns_topic_subscription.alerts_email[0].endpoint == "ops@example.com" && aws_sns_topic_subscription.alerts_email[0].protocol == "email"
    error_message = "alarms must email alarm_email"
  }
  assert {
    condition     = toset(keys(aws_cloudwatch_metric_alarm.instance_status)) == toset(["liferay-1", "liferay-2", "search"])
    error_message = "every instance needs a status-check alarm"
  }
  assert {
    condition     = length(aws_cloudwatch_metric_alarm.rds_cpu) == 1 && length(aws_cloudwatch_metric_alarm.rds_free_storage) == 1 && length(aws_cloudwatch_metric_alarm.alb_no_healthy_hosts) == 1
    error_message = "RDS and load balancer alarms expected in HA"
  }
  assert {
    condition     = length(aws_cloudwatch_event_target.guardduty_findings) == 1
    error_message = "high GuardDuty findings must go to the alert topic"
  }
  assert {
    condition     = aws_wafv2_web_acl.main[0].scope == "REGIONAL" && length(aws_wafv2_web_acl_association.alb) == 1
    error_message = "a regional web ACL must be attached to the load balancer"
  }
  assert {
    condition     = alltrue([for r in aws_wafv2_web_acl.main[0].rule : r.name == "rate-limit-per-ip" ? length(r.action[0].block) == 1 : length(r.override_action[0].none) == 1])
    error_message = "waf_mode = block must block with every rule"
  }
  assert {
    condition     = startswith(aws_cloudwatch_log_group.waf[0].name, "aws-waf-logs-") && length(aws_wafv2_web_acl_logging_configuration.main[0].redacted_fields) == 2
    error_message = "WAF must log to an aws-waf-logs- group with cookies and authorization redacted"
  }
}

run "single_waf_count_alarms" {
  command = apply
  variables {
    deployment_mode = "single"
    alarm_email     = "ops@example.com"
    waf_mode        = "count"
  }
  assert {
    condition     = alltrue([for r in aws_wafv2_web_acl.main[0].rule : r.name == "rate-limit-per-ip" ? length(r.action[0].count) == 1 : length(r.override_action[0].count) == 1])
    error_message = "waf_mode = count must only count with every rule"
  }
  assert {
    condition     = toset(keys(aws_cloudwatch_metric_alarm.instance_status)) == toset(["liferay-1"]) && length(aws_cloudwatch_metric_alarm.rds_cpu) == 0
    error_message = "single mode: one instance alarm and no RDS alarms"
  }
  assert {
    condition     = length(aws_cloudwatch_event_rule.guardduty_findings) == 0
    error_message = "no GuardDuty rule without enable_guardduty"
  }
  assert {
    condition     = length(aws_cloudwatch_metric_alarm.instance_disk) == 0
    error_message = "no disk alarms without the CloudWatch agent (enable_cloudwatch_logs)"
  }
}

run "ha_cloudwatch_logs" {
  command = apply
  variables {
    deployment_mode        = "ha"
    enable_cloudwatch_logs = true
    log_retention_days     = 90
    alarm_email            = "ops@example.com"
  }
  assert {
    condition     = toset([for g in aws_cloudwatch_log_group.stack : g.name]) == toset(["/liferay-poc/liferay", "/liferay-poc/elasticsearch", "/liferay-poc/postgres", "/liferay-poc/bootstrap"]) && alltrue([for g in aws_cloudwatch_log_group.stack : g.retention_in_days == 90])
    error_message = "four log groups under /<name>/ with log_retention_days"
  }
  assert {
    condition     = strcontains(aws_iam_role_policy.instance_logs[0].policy, "log-group:/liferay-poc/*") && strcontains(aws_iam_role_policy.instance_logs[0].policy, "CWAgent") && !strcontains(aws_iam_role_policy.instance_logs[0].policy, "logs:*")
    error_message = "instances may only write to this stack's log groups and the CWAgent namespace"
  }
  assert {
    # Node 2 and the search node are new in this run; node 1 keeps its earlier user data (ignore_changes).
    condition     = alltrue([for u in [aws_instance.liferay[1].user_data, aws_instance.search[0].user_data] : strcontains(u, "CLOUDWATCH_LOGS=true") && strcontains(u, "LOG_GROUP_PREFIX=/liferay-poc")])
    error_message = "host.env must turn CloudWatch Logs on"
  }
  assert {
    condition     = strcontains(aws_instance.liferay[1].user_data, "INSTANCE_NAME=liferay-poc-liferay-2")
    error_message = "host.env must name node 2's log stream"
  }
  assert {
    condition     = strcontains(aws_instance.search[0].user_data, "INSTANCE_NAME=liferay-poc-search")
    error_message = "host.env must name the search node's log stream"
  }
  assert {
    condition     = toset(keys(aws_cloudwatch_metric_alarm.instance_disk)) == toset(["liferay-1", "liferay-2", "search"]) && toset(keys(aws_cloudwatch_metric_alarm.instance_memory)) == toset(["liferay-1", "liferay-2", "search"])
    error_message = "memory and disk alarms for every instance when the agent reports them"
  }
}

run "no_github_no_license" {
  command = apply
  variables {
    github_repository = ""
    license_file      = "./tests/does-not-exist.xml"
  }
  assert {
    condition     = length(aws_iam_role.github_actions) == 0 && length(aws_s3_object.license) == 0
    error_message = "no CI role without repo; no license object without file"
  }
}

run "reject_bad_name" {
  command = plan
  variables { name = "Bad_Name" }
  expect_failures = [var.name]
}
run "reject_bad_mode" {
  command = plan
  variables { deployment_mode = "cluster" }
  expect_failures = [var.deployment_mode]
}
run "reject_bad_runtime" {
  command = plan
  variables { liferay_runtime = "jboss" }
  expect_failures = [var.liferay_runtime]
}
run "reject_one_ha_node" {
  command = plan
  variables { liferay_node_count = 1 }
  expect_failures = [var.liferay_node_count]
}
run "reject_bad_oidc_prefix" {
  command = plan
  variables { github_oidc_subject_prefix = "Liferay-Community-APAC/x" }
  expect_failures = [var.github_oidc_subject_prefix]
}
run "reject_bad_waf_mode" {
  command = plan
  variables { waf_mode = "on" }
  expect_failures = [var.waf_mode]
}
run "reject_bad_alarm_email" {
  command = plan
  variables { alarm_email = "not-an-email" }
  expect_failures = [var.alarm_email]
}
run "reject_bad_log_retention" {
  command = plan
  variables { log_retention_days = 10 }
  expect_failures = [var.log_retention_days]
}
