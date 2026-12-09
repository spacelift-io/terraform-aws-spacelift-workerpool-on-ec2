# The log group names are hardcoded in the awslogs agent configuration of the Spacelift worker AMI
# (https://github.com/spacelift-io/spacelift-worker-image). With `log_group_name_prefix` set, the
# user data prefixes the names in that configuration at boot, so the names created here match.

locals {
  log_groups = var.manage_log_groups ? toset(["spacelift-info.log", "spacelift-errors.log"]) : []
}

resource "aws_cloudwatch_log_group" "this" {
  for_each = local.log_groups

  region            = local.region
  name              = "${var.log_group_name_prefix}${each.key}"
  retention_in_days = var.cloudwatch_log_group_retention
  kms_key_id        = var.cloudwatch_kms_key_id
  log_group_class   = var.cloudwatch_log_group_class
  tags              = var.additional_tags
}
