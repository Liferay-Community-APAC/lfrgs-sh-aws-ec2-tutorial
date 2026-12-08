variable "region" {
  description = "AWS region for every resource, for example ap-northeast-1."
  type        = string
}

variable "name" {
  description = "Stack name. Prefixes resource names, tags the instances (LiferayStack) and names the SSM parameters (/<name>/...)."
  type        = string
  default     = "liferay-poc"

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{2,23}$", var.name))
    error_message = "Use 3 to 24 lowercase letters, digits and hyphens, starting with a letter."
  }
}

variable "deployment_mode" {
  description = "single: one EC2 instance runs Liferay, PostgreSQL and Elasticsearch. ha: an ALB in front of several Liferay instances, RDS Multi-AZ, EFS and a search instance."
  type        = string
  default     = "single"

  validation {
    condition     = contains(["single", "ha"], var.deployment_mode)
    error_message = "deployment_mode must be single or ha."
  }
}

variable "liferay_runtime" {
  description = "docker: Liferay runs as a container from the official (or your custom) image. tomcat: Liferay runs from the Tomcat bundle as a systemd service."
  type        = string
  default     = "docker"

  validation {
    condition     = contains(["docker", "tomcat"], var.liferay_runtime)
    error_message = "liferay_runtime must be docker or tomcat."
  }
}

variable "liferay_version" {
  description = "Liferay DXP release, as in releases.liferay.com (without the dxp- prefix). Sets the stock Docker image tag and the Tomcat bundle. 2026.q3.8 is the latest promoted release; for the LTS line use 2026.q1.13-lts (the release this guide was first tested with)."
  type        = string
  default     = "2026.q3.8"
}

variable "enable_mcp" {
  description = "Turn on Liferay's MCP server at /o/mcp (2026.Q3 and later): the beta feature flag LPD-63311 plus MCPServerConfiguration enabled. Connect Claude to it through an SSM tunnel (section 11.2)."
  type        = bool
  default     = true
}

variable "elasticsearch_version" {
  description = "Elasticsearch version for the search service. 8.19.20 is the sidecar version DXP 2026.Q3.8 (and 2026.Q1.13) ships."
  type        = string
  default     = "8.19.20"
}

variable "allowed_cidrs" {
  description = "CIDR blocks allowed to reach the load balancer on ports 80 and 443. Restrict this to your own IP for a PoC."
  type        = list(string)
}

variable "vpc_cidr" {
  description = "CIDR block of the new VPC. Two public and two private /20 subnets are carved from it."
  type        = string
  default     = "10.20.0.0/16"
}

variable "nat_gateway_per_az" {
  description = "ha mode: one NAT gateway per Availability Zone (two) instead of one, so losing one zone doesn't cut the other zone's outbound access. Each extra gateway adds an hourly charge plus data processing."
  type        = bool
  default     = false
}

variable "liferay_node_count" {
  description = "Number of Liferay instances in ha mode (spread across two Availability Zones). Ignored in single mode."
  type        = number
  default     = 2

  validation {
    condition     = var.liferay_node_count >= 2 && var.liferay_node_count <= 6
    error_message = "Use 2 to 6 Liferay nodes."
  }
}

variable "liferay_instance_type" {
  description = "Instance type for Liferay. In single mode it also runs PostgreSQL and Elasticsearch."
  type        = string
  default     = "m6i.xlarge"
}

variable "liferay_heap" {
  description = "Liferay JVM heap (-Xms and -Xmx). About half of the instance memory when it shares the instance (single), more when it does not."
  type        = string
  default     = "6g"
}

variable "search_instance_type" {
  description = "Instance type for the Elasticsearch instance (ha mode)."
  type        = string
  default     = "m6i.large"
}

variable "elasticsearch_heap" {
  description = "Elasticsearch JVM heap. Up to half the memory of the instance it runs on."
  type        = string
  default     = "2g"
}

variable "db_instance_class" {
  description = "RDS instance class (ha mode)."
  type        = string
  default     = "db.m6g.large"
}

variable "db_engine_version" {
  description = "RDS PostgreSQL major version (ha mode). Check it is in the compatibility matrix of your DXP release."
  type        = string
  default     = "16"
}

variable "root_volume_size" {
  description = "Root EBS volume size in GiB for each instance. In single mode it also holds the database, the search index and Documents and Media."
  type        = number
  default     = 100
}

variable "acm_certificate_arn" {
  description = "ACM certificate ARN for HTTPS on the load balancer. Leave empty for HTTP only (testing)."
  type        = string
  default     = ""
}

variable "virtual_host" {
  description = "Host name users browse to, for example liferay.example.com. Sets company.default.virtual.host.name. Leave empty to use the load balancer's DNS name."
  type        = string
  default     = ""
}

variable "license_file" {
  description = "Path to your Liferay DXP activation key (XML), uploaded to the artifact bucket. Never commit the file."
  type        = string
  default     = "../license/license.xml"
}

variable "github_repository" {
  description = "GitHub repository (owner/name) whose Actions may push images and deploy, for example Liferay-Community-APAC/lfrgs-sh-aws-ec2-sample-workspace. Empty skips the CI/CD role."
  type        = string
  default     = ""
}

variable "github_oidc_subject_prefix" {
  description = "OIDC subject prefix GitHub sends for github_repository. Empty means the classic repo:<owner>/<name>. Repositories using GitHub's immutable subject format send repo:<owner>@<owner-id>/<name>@<repo-id>: get it with gh api repos/<owner>/<name>/actions/oidc/customization/sub --jq .sub_claim_prefix."
  type        = string
  default     = ""

  validation {
    condition     = var.github_oidc_subject_prefix == "" || startswith(var.github_oidc_subject_prefix, "repo:")
    error_message = "Use the sub_claim_prefix GitHub reports, which starts with repo:."
  }
}

variable "create_github_oidc_provider" {
  description = "Create the GitHub OIDC identity provider. Set to false if the account already has one for token.actions.githubusercontent.com."
  type        = bool
  default     = true
}

variable "force_destroy" {
  description = "Let terraform destroy delete the non-empty S3 bucket and ECR repository, and skip the final RDS snapshot. Keep true for a PoC only."
  type        = bool
  default     = true
}

#
# Optional production hardening (all off by default; see README section 14.1).
#

variable "enable_guardduty" {
  description = "Turn on Amazon GuardDuty threat detection in this region. Only one detector can exist per account and region: leave false if the account (or your AWS Organization) already has GuardDuty on."
  type        = bool
  default     = false
}

variable "enable_cloudtrail" {
  description = "Create a multi-region CloudTrail trail that records every API call in the account to a private, encrypted S3 bucket. Leave false if the account (or your AWS Organization) already has a trail."
  type        = bool
  default     = false
}

variable "cloudtrail_retention_days" {
  description = "Days to keep CloudTrail log files in the S3 bucket (enable_cloudtrail)."
  type        = number
  default     = 365

  validation {
    condition     = var.cloudtrail_retention_days >= 30
    error_message = "Keep CloudTrail logs for at least 30 days."
  }
}

variable "alarm_email" {
  description = "Email address for CloudWatch alarms (load balancer, instances, RDS) and high-severity GuardDuty findings. Empty creates no alarms. AWS emails a confirmation link first: alerts arrive only after it is clicked."
  type        = string
  default     = ""

  validation {
    condition     = var.alarm_email == "" || can(regex("^[^@\\s]+@[^@\\s]+\\.[^@\\s]+$", var.alarm_email))
    error_message = "Use one email address, or leave it empty."
  }
}

variable "waf_mode" {
  description = "AWS WAF on the load balancer. off: no WAF. count: rules only log what they would block (start here and read the WAF logs). block: rules block matching requests."
  type        = string
  default     = "off"

  validation {
    condition     = contains(["off", "count", "block"], var.waf_mode)
    error_message = "waf_mode must be off, count or block."
  }
}

variable "waf_rate_limit" {
  description = "Requests one IP address may send in 5 minutes before the WAF rate rule applies (waf_mode count or block). A Liferay page can load dozens of resources, and a whole office may share one IP: keep it generous."
  type        = number
  default     = 3000

  validation {
    condition     = var.waf_rate_limit >= 100 && var.waf_rate_limit <= 2000000000
    error_message = "Use 100 or more requests per 5 minutes."
  }
}

variable "enable_cloudwatch_logs" {
  description = "Send logs to CloudWatch Logs (<name>/liferay, /elasticsearch, /postgres, /bootstrap) through Docker's awslogs driver and the CloudWatch agent, which also reports memory and disk use. With alarm_email, adds memory and disk alarms per instance. Existing instances pick it up only after host.env is updated (README section 14.1)."
  type        = bool
  default     = false
}

variable "log_retention_days" {
  description = "Days CloudWatch Logs keeps the stack's logs (enable_cloudwatch_logs)."
  type        = number
  default     = 30

  validation {
    condition     = contains([1, 3, 5, 7, 14, 30, 60, 90, 120, 150, 180, 365, 400, 545, 731, 1096, 1827, 2192, 2557, 2922, 3288, 3653], var.log_retention_days)
    error_message = "Use a retention CloudWatch Logs supports: 1, 3, 5, 7, 14, 30, 60, 90, 120, 150, 180, 365, 400, 545, 731, 1096, 1827, 2192, 2557, 2922, 3288 or 3653 days."
  }
}
