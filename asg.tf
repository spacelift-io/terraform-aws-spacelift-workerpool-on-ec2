data "aws_region" "this" {}

locals {
  launcher_s3_uri  = var.selfhosted_configuration.s3_uri == null ? "" : var.selfhosted_configuration.s3_uri
  launcher_version = var.selfhosted_configuration.launcher_version == null ? "" : var.selfhosted_configuration.launcher_version
  # The self-hosted mode is on when the launcher comes from the customer's bucket or from
  # the versioned self-hosted path on the downloads CDN.
  selfhosted = local.launcher_s3_uri != "" || local.launcher_version != ""

  # Shared by both user-data templates. The self-hosted template copies this into
  # run-launcher.sh through a quoted heredoc, so dollar signs must stay literal.
  custom_user_data = join("\n", [
    local.worker_comms_configuration,
    local.secure_env_vars,
    local.env_vars_secret_arn_exports,
    var.configuration,
  ])

  selfhosted_user_data = templatefile("${path.module}/user_data/selfhosted.tftpl", {
    custom_user_data               = local.custom_user_data
    pre_launch_user_data           = var.pre_launch_user_data
    run_launcher_as_spacelift_user = var.selfhosted_configuration.run_launcher_as_spacelift_user == null ? true : var.selfhosted_configuration.run_launcher_as_spacelift_user
    launcher_s3_uri                = local.launcher_s3_uri
    launcher_version               = local.launcher_version
    launcher_name                  = coalesce(var.selfhosted_configuration.launcher_fips, false) ? "spacelift-launcher-fips" : "spacelift-launcher"
    binaries_download_base_url     = local.binaries_download_base_url
    http_proxy_config              = var.selfhosted_configuration.http_proxy_config == null ? "" : var.selfhosted_configuration.http_proxy_config
    https_proxy_config             = var.selfhosted_configuration.https_proxy_config == null ? "" : var.selfhosted_configuration.https_proxy_config
    no_proxy_config                = var.selfhosted_configuration.no_proxy_config == null ? "" : var.selfhosted_configuration.no_proxy_config
    region                         = local.region
    power_off_on_error             = var.selfhosted_configuration.power_off_on_error == null ? true : var.selfhosted_configuration.power_off_on_error
    disable_cloudwatch_agent       = var.disable_cloudwatch_agent
    ca_certificates                = local.effective_ca_certificates
    s3_bucket_name                 = var.selfhosted_configuration.s3_bucket_name == null ? "" : var.selfhosted_configuration.s3_bucket_name
    s3_object_key                  = var.selfhosted_configuration.s3_object_key == null ? "" : var.selfhosted_configuration.s3_object_key
    load_custom_certs              = var.selfhosted_configuration.load_custom_certs == null ? "" : var.selfhosted_configuration.load_custom_certs
  })

  binaries_download_base_url = var.binaries_download_base_url != "" ? var.binaries_download_base_url : "https://downloads.${var.domain_name}"

  user_data = local.selfhosted ? local.selfhosted_user_data : local.saas_user_data

  saas_user_data = templatefile("${path.module}/user_data/saas.tftpl", {
    custom_user_data           = local.custom_user_data
    pre_launch_user_data       = var.pre_launch_user_data
    binaries_download_base_url = local.binaries_download_base_url
    poweroff_delay             = var.poweroff_delay
    region                     = local.region
    disable_cloudwatch_agent   = var.disable_cloudwatch_agent
  })
}

resource "terraform_data" "user_data" {
  input = base64encode(local.user_data)

  lifecycle {
    precondition {
      condition     = length(local.user_data) <= 16384
      error_message = <<EOT
EC2 limits user data to 16 KB and this configuration generates ${length(local.user_data)} bytes. The biggest contributors are usually 'ca_bundle' or 'selfhosted_configuration.ca_certificates', 'pre_launch_user_data' and 'configuration'. Move large CA bundles or scripts to S3 ('selfhosted_configuration.load_custom_certs') or into a custom AMI.
EOT
    }
  }
}

module "asg" {
  source  = "terraform-aws-modules/autoscaling/aws"
  version = "~> 9.0"

  region = local.region
  name   = local.base_name

  iam_instance_profile_arn = aws_iam_instance_profile.this.arn
  image_id                 = var.ami_id == "" ? data.aws_ami.this[0].id : var.ami_id
  instance_type            = var.ec2_instance_type
  network_interfaces       = var.network_interfaces
  security_groups          = var.security_groups
  enable_monitoring        = var.enable_monitoring
  instance_refresh         = var.instance_refresh
  instance_market_options  = var.instance_market_options

  # Adding or removing an initial lifecycle hook replaces the ASG, so the hook
  # is created here only when var.separate_lifecycle_hook is false.
  initial_lifecycle_hooks = local.lifecycle_manager_enabled && !var.separate_lifecycle_hook ? [
    local.drain_worker_lifecycle_hook
  ] : []

  block_device_mappings = [
    {
      # Root volume
      device_name = "/dev/xvda"
      no_device   = 0
      ebs = {
        delete_on_termination = true
        encrypted             = var.volume_encryption
        kms_key_id            = var.volume_encryption ? var.volume_encryption_kms_key_id : null
        throughput            = var.volume_throughput
        volume_size           = var.volume_size
        volume_type           = "gp3"
      }
    }
  ]

  # Auto scaling group
  wait_for_capacity_timeout = 0

  termination_policies = [
    "OldestLaunchTemplate", # First look at the oldest launch template.
    "OldestInstance",       # When that has not changed, kill oldest instances first.
  ]

  enabled_metrics     = var.enabled_metrics
  vpc_zone_identifier = var.vpc_subnets

  health_check_grace_period = 30
  health_check_type         = "EC2"
  default_cooldown          = 10

  min_size = var.min_size
  max_size = var.max_size

  # Do not manage desired capacity!
  desired_capacity = null

  metadata_options = {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = var.disable_container_credentials ? 1 : 2
  }

  # Launch template versioning
  default_version         = var.launch_template_default_version
  launch_template_version = var.launch_template_version
  update_default_version  = var.launch_template_update_default_version

  suspended_processes = var.autoscaling_configuration != null ? [
    # Prevents the ASG from terminating instances for rebalancing between AZs,
    # which triggered right after termination of instances by lambda
    "AZRebalance"
  ] : []

  user_data = terraform_data.user_data.output

  tag_specifications = var.tag_specifications
  tags = merge(var.additional_tags,
    {
      "WorkerPoolID" : var.worker_pool_id
    }
  )

}

# Same hook as above, attached to the existing ASG without replacing it.
resource "aws_autoscaling_lifecycle_hook" "drain_worker" {
  count = local.lifecycle_manager_enabled && var.separate_lifecycle_hook ? 1 : 0

  region                 = local.region
  autoscaling_group_name = module.asg.autoscaling_group_name

  name                    = local.drain_worker_lifecycle_hook.name
  default_result          = local.drain_worker_lifecycle_hook.default_result
  heartbeat_timeout       = local.drain_worker_lifecycle_hook.heartbeat_timeout
  lifecycle_transition    = local.drain_worker_lifecycle_hook.lifecycle_transition
  notification_target_arn = local.drain_worker_lifecycle_hook.notification_target_arn
  role_arn                = local.drain_worker_lifecycle_hook.role_arn
}
