variable "region" {
  type        = string
  description = <<EOF
  AWS region to deploy the worker pool into. Defaults to the region of the provider configuration.
  Every regional resource (Auto Scaling group, launch template AMI lookup, Secrets Manager, SSM, CloudWatch Logs,
  Lambda functions, SQS, EventBridge, and the secure environment variables KMS key lookup) is created in this region.
  The VPC subnets and security groups passed in must belong to this region, and a pinned ami_id must exist in it.
EOF
  default     = null
}

variable "ami_id" {
  type        = string
  description = "ID of the Spacelift AMI. If left empty, the latest Spacelift AMI will be used."
  default     = ""
}

variable "byo_ssm" {
  type = object({
    name = string
    arn  = string
  })
  description = <<EOF
  Name and ARN of the SSM parameter to use for the autoscaler. If left empty, the parameter will be created for you.
  The parameter should only contain the Spacelift API key secret in plain text.
EOF
  default     = null
}

variable "byo_secretsmanager" {
  type = object({
    name = string
    arn  = string
    keys = list(string)
  })
  description = <<EOF
  Name and ARN of the Secrets Manager secret to use for the autoscaler and keys to export. If left empty, the secret will be created for you.
  The keys will be exported as environment variables in the format `export {key}=$(echo $SECRET_VALUE | jq -r '.{key}')`.
    The secret value must be a JSON object with the keys specified in the list. For example, if the list is ["key_1", "key_2"], the secret value must be:
    {
      "key_1": "value_1",
      "key_2": "value_2"
    }
EOF
  default     = null
}

variable "ami_architecture" {
  type        = string
  description = "Architecture of the Spacelift AMI. Currently, only x86_64 or arm64 are supported."
  default     = "x86_64"
  validation {
    condition     = contains(["x86_64", "arm64"], var.ami_architecture)
    error_message = "Currently, only x86_64 or arm64 are supported."
  }
}

variable "env_vars" {
  description = <<EOF
  Environment variables to pass to all worker pool components (EC2 workers, autoscaler Lambda, and lifecycle manager Lambda).
  Each entry can be one of two kinds:
  - plain:     { value = "..." }                   — passed as-is
  - sensitive: { value = "...", sensitive = true }  — redacted in plan/apply output, stored in Secrets Manager for EC2
                                                      workers and as individual Secrets Manager secrets for Lambda functions.
  To pass a value that already lives in Secrets Manager use var.secret_env_var_arns instead.
EOF
  sensitive   = true
  type = map(object({
    value     = optional(string)
    sensitive = optional(bool, false)
  }))
  default = {}

  # A sensitive entry gets its own Secrets Manager secret per Lambda, keyed on the entry name alone, so
  # a missing value surfaces as a provider error at apply time instead of being quietly dropped.
  # Skipped for values that are still unknown at plan time; those are re-checked during apply.
  validation {
    condition = alltrue([
      for _, cfg in var.env_vars : cfg.value != null if cfg.sensitive == true
    ])
    error_message = "Every env_vars entry with 'sensitive = true' must also set 'value'."
  }

  validation {
    condition     = length(var.env_vars) > 0 || var.byo_secretsmanager != null || length(var.secret_env_var_arns) > 0 || var.configuration != ""
    error_message = <<EOT
      Either var.env_vars, var.byo_secretsmanager, or var.configuration must be set.

      You must supply either 'env_vars', 'var.byo_secretsmanager' or 'configuration' to the module.
    EOT
  }
}

variable "secret_env_var_arns" {
  description = <<EOF
  Map of environment variable name to an existing Secrets Manager secret ARN.
  Terraform never reads the secret value. EC2 workers fetch the secret at startup; Lambda functions receive a
  NAME_SECRET_ARN environment variable pointing to the secret, which is fetched via the AWS Parameters and
  Secrets Lambda Extension at runtime.
  The values may be resource-computed ARNs (e.g. aws_secretsmanager_secret.foo.arn).
EOF
  type        = map(string)
  default     = {}
}


variable "configuration" {
  type        = string
  description = <<EOF
  Plain text user configuration. This allows you to pass any
  non-secret variables to the worker. This configuration is directly
  inserted into the user data script without encryption.
EOF
  default     = ""
}

variable "pre_launch_user_data" {
  type        = string
  description = <<EOF
  Shell script run as root during instance boot, before the Spacelift launcher
  starts. Use it for host setup such as installing packages that are not in the
  worker AMI. Environment variables exported here are not passed to the
  launcher - use `configuration` or `env_vars` for those.
EOF
  default     = ""
}

variable "disable_container_credentials" {
  type        = bool
  description = <<EOF
  If true, the run container will not be able to access the instance profile
  credentials by talking to the EC2 metadata endpoint. This is done by setting
  the number of hops in IMDSv2 to 1. Since the Docker container goes through an
  extra NAT step, this still allows the launcher to talk to the endpoint, but
  prevents the container from doing so.
  EOF
  default     = true
}

variable "domain_name" {
  type        = string
  description = "Top-level domain name to use for pulling the launcher binary"
  default     = "spacelift.io"
}

variable "worker_comms_protocol" {
  type        = string
  description = "Transport used by workers to receive work. HTTP long-polling is the default; set to \"mqtt\" only as a temporary migration fallback."
  default     = "poll"

  validation {
    condition     = contains(["poll", "mqtt"], var.worker_comms_protocol)
    error_message = "worker_comms_protocol must be either \"poll\" or \"mqtt\"."
  }
}

variable "worker_comms_url" {
  type        = string
  description = "Base URL of the Spacelift server used for HTTP long-polling. Required when worker_comms_protocol is \"poll\". Use https://app.spacelift.io for EU SaaS, https://app.us.spacelift.io for US SaaS, or the base URL of your self-hosted or FedRAMP Spacelift server."
  default     = null

  validation {
    condition     = var.worker_comms_url == null || can(regex("^https://[A-Za-z0-9.-]+(:[0-9]+)?/?$", var.worker_comms_url))
    error_message = "worker_comms_url must be an HTTPS base URL containing only a scheme and host."
  }

  validation {
    condition     = var.worker_comms_protocol != "poll" || var.worker_comms_url != null
    error_message = <<EOT
'worker_comms_url' must be set when 'worker_comms_protocol' is "poll". Use https://app.spacelift.io for EU SaaS, https://app.us.spacelift.io for US SaaS, or the base URL of your self-hosted or FedRAMP Spacelift server. To temporarily remain on MQTT, set 'worker_comms_protocol' to "mqtt".
EOT
  }
}

variable "binaries_download_base_url" {
  type        = string
  description = <<EOF
  Base URL (scheme + host, no trailing slash, no path) used to download the launcher binary
  via user_data. Workers read `<base URL>/launcher-manifest.json` to pick the launcher build,
  and fall back to the canonical file names when the manifest is missing or invalid.

  Defaults to `https://downloads.<var.domain_name>` when unset, preserving backward
  compatibility for existing callers.
EOF
  default     = ""
}

variable "ec2_instance_type" {
  type        = string
  description = "EC2 instance type for the workers. If an arm64-based AMI is used, this must be an arm64-based instance type."
  default     = "t3.micro"
}

variable "enabled_metrics" {
  type        = list(string)
  description = "List of CloudWatch metrics enabled on the ASG"
  default = [
    "GroupDesiredCapacity",
    "GroupInServiceInstances",
    "GroupMaxSize",
    "GroupMinSize",
    "GroupPendingInstances",
    "GroupStandbyInstances",
    "GroupTerminatingInstances",
    "GroupTotalInstances",
  ]
}

variable "custom_iam_role_name" {
  description = "Name of an existing IAM to use. Used `when create_iam_role` = `false`"
  type        = string
  default     = ""
}

variable "create_iam_role" {
  description = "Determines whether an IAM role is created or to use an existing IAM role"
  type        = bool
  default     = true
}

variable "launch_template_version" {
  description = "Launch template version. Can be version number, `$Latest`, or `$Default`"
  type        = string
  default     = null
}

variable "launch_template_default_version" {
  description = "Default Version of the launch template"
  type        = string
  default     = null
}

variable "launch_template_update_default_version" {
  description = "Whether to update Default Version each update. Conflicts with `default_version`"
  type        = bool
  default     = null
}

variable "lifecycle_hook_timeout" {
  description = "Heartbeat timeout (seconds) for the EC2_INSTANCE_TERMINATING lifecycle hook. While a terminating worker still has a run in progress, the lifecycle manager heartbeats the hook on every re-check, so this only needs to exceed the interval between checks — not your longest run. Total drain wait is bounded by the lifecycle manager's retry budget (roughly 90 minutes at the default) and AWS's cap of 100x this value or 48h, whichever is smaller."
  type        = number
  default     = 300
}

variable "separate_lifecycle_hook" {
  description = "Create the `DrainWorkerLifecycleHook` as a separate `aws_autoscaling_lifecycle_hook` instead of an initial lifecycle hook on the ASG. Set it to `true` when upgrading from v7.x or earlier with the autoscaler enabled and without `instance_refresh`: the ASG then gets the hook without being replaced. Changing it on an ASG that already has the hook replaces the ASG, so leave it as it is once applied."
  type        = bool
  default     = false
}

variable "min_size" {
  type        = number
  description = "Minimum numbers of workers to spin up"
  default     = 0
}

variable "max_size" {
  type        = number
  description = "Maximum number of workers to spin up"
  default     = 10
}

variable "poweroff_delay" {
  type        = number
  description = "Number of seconds to wait before powering the EC2 instance off after the Spacelift launcher stopped"
  default     = 15
}

variable "secure_env_vars_kms_key_id" {
  type        = string
  description = "KMS key ID to use for encrypting the secure strings, default is the default KMS key"
  default     = null
}

variable "security_groups" {
  type        = list(string)
  description = "List of security groups to use"
}

variable "tag_specifications" {
  description = "Tag specifications to set on the launch template, which will apply to the instances at launch"
  type = list(object({
    resource_type = string
    tags          = optional(map(string), {})
  }))
  default = []
}

variable "volume_encryption" {
  type        = bool
  default     = false
  description = "Whether to encrypt the EBS volume"
}

variable "volume_encryption_kms_key_id" {
  description = "KMS key ID to use for encrypting the EBS volume"
  type        = string
  default     = null
}

variable "volume_size" {
  type        = number
  default     = 40
  description = "Size of instance EBS volume"
}

variable "volume_throughput" {
  type        = number
  default     = null
  description = "Throughput in MiB/sec for instance EBS volume"
}

variable "vpc_subnets" {
  type        = list(string)
  description = "List of VPC subnets to use"
}

variable "network_interfaces" {
  description = "List of network interface configurations for the launch template. Use to set associate_public_ip_address or other NIC-level options. When set, any security_groups specified at the top level are automatically merged into each network interface entry by the underlying autoscaling module."
  type        = list(any)
  default     = null
}

variable "worker_pool_id" {
  type        = string
  description = "ID (ULID) of the the worker pool."
  validation {
    condition     = can(regex("^[0-9A-HJKMNP-TV-Z]+$", var.worker_pool_id))
    error_message = "The worker pool ID must be a valid ULID (eg 01HCC6QZ932J7WDF4FTVM9QMEP)."
  }
}

variable "base_name" {
  type        = string
  description = "Base name for resources. If unset, it defaults to `sp5ft-$${var.worker_pool_id}`."
  nullable    = true
  default     = null
}

variable "enable_monitoring" {
  description = "Enables/disables detailed monitoring"
  type        = bool
  default     = true
}

locals {
  byo_ssm_creds_supplied = alltrue([
    local.byo_ssm,
    can(var.spacelift_api_credentials.api_key_endpoint),
    can(var.spacelift_api_credentials.api_key_id),
  ])

  generated_ssm_creds_supplied = alltrue([
    !local.byo_ssm,
    can(var.spacelift_api_credentials.api_key_endpoint),
    can(var.spacelift_api_credentials.api_key_id),
    can(var.spacelift_api_credentials.api_key_secret),
  ])
}

variable "instance_refresh" {
  description = "If this block is configured, start an Instance Refresh when this Auto Scaling Group is updated based on instance refresh configration."
  type        = any
  default     = null

  validation {
    condition     = (var.instance_refresh == null && var.autoscaling_configuration == null) || local.generated_ssm_creds_supplied || local.byo_ssm_creds_supplied
    error_message = "The instance refresh functionality requires api credentials to be passed in the 'spacelift_api_credentials' variable or var.byo_ssm provided."
  }
}

variable "instance_market_options" {
  description = <<EOF
  The market (purchasing) option for the instance. Configuration block for setting
  up an instance on Spot vs On-Demand markets in the launch template.

  Configuration:
  - market_type: (Required) Type of market for the instance. Valid values: "spot"
  - spot_options: (Optional) Block to configure the Spot request
    - max_price: (Optional) The maximum hourly price you're willing to pay for the instance.
      If not specified, you will pay the current Spot price (recommended). AWS does not
      recommend using this parameter as it can lead to increased interruptions.
      The price will never exceed the On-Demand price. Format: "0.05" (string)
    - spot_instance_type: (Optional) The Spot instance request type. For Auto Scaling Groups,
      use "one-time" as ASG handles requesting new instances. Valid values:
      "one-time" (recommended for ASG) or "persistent"
    - instance_interruption_behavior: (Optional) Indicates Spot instance behavior when
      interrupted. Valid values: "terminate" (default), "stop", or "hibernate".
      For persistent requests, "stop" and "hibernate" are valid.
    - block_duration_minutes: (Optional, Deprecated) The required duration for Spot block
      instances in minutes. Note: Spot blocks are deprecated by AWS.

  Example configuration for spot instances:
  {
    market_type = "spot"
    spot_options = {
      spot_instance_type             = "one-time"
      instance_interruption_behavior = "terminate"
      # max_price omitted to use current Spot price (recommended)
    }
  }

  ⚠️ WARNING: Spot instances are NOT recommended for critical workloads as they can be
  interrupted with only 2 minutes notice, potentially causing:
  - Incomplete or corrupted Terraform state
  - Failed deployments leaving infrastructure in inconsistent state
  - Loss of work-in-progress for long-running operations
  Use only for non-critical development, testing, or ephemeral workloads.

  Note: Auto Scaling Groups only support 'one-time' Spot instance requests with no duration.
  EOF
  type        = any
  default     = null
}

variable "iam_permissions_boundary" {
  type        = string
  default     = null
  description = "ARN of the policy that is used to set the permissions boundary for any IAM roles."
}

variable "additional_tags" {
  description = "Additional tags to apply to all resources"
  type        = map(string)
  default     = {}
}

variable "ca_bundle" {
  type        = string
  default     = null
  description = <<EOF
  Base64-encoded PEM CA certificate or chain to trust the Spacelift API when self-hosting with a private CA.
  Applies to the whole worker pool and takes precedence over selfhosted_configuration.ca_certificates.
  Example: base64encode(file("ca.pem")).
  EOF
}

variable "autoscaling_configuration" {
  description = <<EOF
  Configuration for the autoscaler Lambda function. If null, the autoscaler will not be deployed. Configuration options are:
  - version: (optional) Version of the autoscaler to deploy (e.g. "v3.0.0"). Defaults to "stable", which is pinned by this module. Set to "latest" to auto-resolve the newest release via the GitHub API. Set GITHUB_TOKEN in the environment to avoid rate limits.
  - architecture: (optional) Instruction set architecture of the autoscaler to use. Can be amd64 or arm64.
  - schedule_expression: (optional) Autoscaler scheduling expression. Default: rate(1 minute).
  - max_create: (optional) The maximum number of instances the utility is allowed to create in a single run.
  - max_terminate: (optional) The maximum number of instances the utility is allowed to terminate in a single run.
  - timeout: (optional) Timeout (in seconds) for a single autoscaling run. The more instances you have, the higher this should be.
  - s3_package: (optional) Configuration to retrieve autoscaler lambda package from a specific S3 bucket.
    - bucket: (mandatory) S3 bucket name
    - key: (mandatory) S3 object key
    - object_version: (optional) S3 object version
  - scale_down_delay: (optional) The number of minutes a worker must be registered to spacelift before it is eligible for termination. Default: 0 minutes.
  - ca_bundle: (optional, DEPRECATED) Use the top-level var.ca_bundle instead, which applies to both the autoscaler and lifecycle manager Lambdas. Still honored as a fallback for backward compatibility.
  EOF

  type = object({
    version             = optional(string, "stable")
    architecture        = optional(string)
    schedule_expression = optional(string)
    max_create          = optional(number)
    max_terminate       = optional(number)
    timeout             = optional(number)
    s3_package = optional(object({
      bucket         = string
      key            = string
      object_version = optional(string)
    }))
    scale_down_delay = optional(number)
    ca_bundle        = optional(string)
  })
  default = null

  validation {
    condition     = var.autoscaling_configuration == null || try(contains(["stable", "latest"], var.autoscaling_configuration.version) || startswith(var.autoscaling_configuration.version, "v"), false)
    error_message = "version must be a release tag starting with \"v\" (e.g. \"v3.0.0\"), \"stable\", or \"latest\"."
  }

  validation {
    condition     = var.autoscaling_configuration == null || local.generated_ssm_creds_supplied || local.byo_ssm_creds_supplied
    error_message = "The autoscaler requires api credentials to be passed in the 'spacelift_api_credentials' variable or var.byo_ssm provided."
  }
}


variable "autoscaling_vpc_subnets" {
  description = "List of VPC subnets to use for the autoscaler Lambda function."
  type        = list(string)
  default     = null
}

variable "autoscaling_vpc_sg_ids" {
  description = "values of the security group to use for the autoscaler Lambda function."
  type        = list(string)
  default     = null
}

variable "autoscaling_tracing_mode" {
  description = "Tracing mode for the autoscaler Lambda function. Can be 'Active' or 'PassThrough'. Default: 'Active'."
  type        = string
  default     = "Active"
  validation {
    condition     = contains(["Active", "PassThrough"], var.autoscaling_tracing_mode)
    error_message = "The autoscaling_tracing_mode must be either 'Active' or 'PassThrough'."
  }
}

variable "selfhosted_configuration" {
  description = <<EOF
  Configuration for selfhosted launcher. Set either s3_uri or launcher_version to enable the selfhosted mode. Configuration options are:
  - s3_uri: (optional) If provided, the launcher binary will be downloaded from that URI. Format: s3://<bucket>/<key>. For example: s3://spacelift-binaries-123ab/spacelift-launcher
  - launcher_version: (optional) Your Spacelift self-hosted version, for example v6.4.3. If provided, the launcher binary for this version is downloaded from `<binaries_download_base_url>/deploy/<version>/` and its GPG signature and checksum are verified before it runs. The Spacelift self-hosted public key (fingerprint 380BD7699053035B71D027B173EBA0CF3B3F4A46) is downloaded from keys.openpgp.org. The architecture is detected on the instance. Must match the version of your self-hosted installation. Cannot be used together with s3_uri.
  - launcher_fips: (optional) Download the FIPS 140 build of the launcher. Only used with launcher_version. Defaults to false.
  - run_launcher_as_spacelift_user: (optional) Whether to run the launcher process as the spacelift user with UID 1983, or to run as root.
  - http_proxy_config: (optional) The value of the HTTP_PROXY environment variable to pass to the launcher, worker containers, and Docker daemon.
  - https_proxy_config: (optional) The value of the HTTPS_PROXY environment variable to pass to the launcher, worker containers, and Docker daemon.
  - no_proxy_config: (optional) The value of the NO_PROXY environment variable to pass to the launcher, worker containers, and Docker daemon.
  - ca_certificates: (optional) List of additional root CAs to install on the instance. Example: ["-----BEGIN CERTIFICATE-----abc123-----END CERTIFICATE-----"].
  - load_custom_certs: (optional) Boolean value true/false to enable loading custom certs from S3. Goes along with the next two configuration options.
  - s3_bucket_name: (optional) The bucket name to pull a custom certificate bundle from S3
  - s3_object_key: (optional) The object key/name of the certificate bundle.
  - power_off_on_error: (optional) Indicates whether the instance should poweroff when the launcher process exits. This allows the machine to be automatically be replaced by the ASG after error conditions. If an instance is crashing during startup, it can be useful to temporarily set this to false to allow you to connect to the instance and investigate.
  EOF

  type = object({
    s3_uri                         = optional(string)
    launcher_version               = optional(string)
    launcher_fips                  = optional(bool)
    run_launcher_as_spacelift_user = optional(bool)
    http_proxy_config              = optional(string)
    https_proxy_config             = optional(string)
    no_proxy_config                = optional(string)
    ca_certificates                = optional(list(string))
    load_custom_certs              = optional(bool)
    s3_bucket_name                 = optional(string)
    s3_object_key                  = optional(string)
    power_off_on_error             = optional(bool)
  })
  default = {
    s3_uri                         = ""
    run_launcher_as_spacelift_user = true
    http_proxy_config              = ""
    https_proxy_config             = ""
    no_proxy_config                = ""
    ca_certificates                = []
    load_custom_certs              = false
    s3_bucket_name                 = ""
    s3_object_key                  = ""
    power_off_on_error             = true
  }

  validation {
    condition = !(
      var.selfhosted_configuration.s3_uri != null && var.selfhosted_configuration.s3_uri != "" &&
      var.selfhosted_configuration.launcher_version != null && var.selfhosted_configuration.launcher_version != ""
    )
    error_message = "selfhosted_configuration.s3_uri and selfhosted_configuration.launcher_version cannot be used together."
  }

  validation {
    condition = (
      var.selfhosted_configuration.launcher_version == null ||
      var.selfhosted_configuration.launcher_version == "" ||
      can(regex("^v[0-9]+\\.[0-9]+\\.[0-9]+(-[0-9A-Za-z.-]+)?$", var.selfhosted_configuration.launcher_version))
    )
    error_message = "selfhosted_configuration.launcher_version must look like v6.4.3."
  }
}

variable "spacelift_api_credentials" {
  description = <<EOF
  Spacelift API credentials. This is used to authenticate the autoscaler and lifecycle manager with Spacelift. The credentials are stored in AWS Secrets Manager and SSM.
  - api_key_id: (mandatory) The ID of the Spacelift API key to use by the launcher.
  - api_key_secret: (optional) The secret corresponding to the Spacelift API key to use by the launcher.
  - api_key_endpoint: (mandatory) The full URL of the Spacelift API endpoint to use by the launcher. Example: https://mycorp.app.spacelift.io
  EOF
  sensitive   = true
  type = object({
    api_key_id       = string
    api_key_secret   = optional(string)
    api_key_endpoint = string
  })
  default = null
}

variable "cloudwatch_log_group_retention" {
  description = "Retention period for the autoscaler, lifecycle manager, and worker CloudWatch Log Groups."
  type        = number
  default     = 60
}

variable "cloudwatch_kms_key_id" {
  description = "ARN of the KMS Key to use for encrypting CloudWatch Log Groups."
  type        = string
  default     = null
}

variable "cloudwatch_log_group_class" {
  description = "The log class of the CloudWatch Log Groups."
  type        = string
  default     = null
}

variable "extra_iam_statements" {
  description = "Extra IAM statements to add to the created IAM role. **All statements should have a SID.** Requires `create_iam_role` to be `true`."
  type        = list(string)
  default     = []
}

variable "disable_cloudwatch_agent" {
  description = <<EOF
  If true, the CloudWatch Agent (pre-installed in the AMI) will be stopped and disabled on instance startup.
  This also prevents the CloudWatchAgentServerPolicy from being attached to the IAM role.

  Note: This only affects the CloudWatch Agent running on the EC2 instances, which collects detailed
  instance-level metrics (CPU, memory, disk, etc.) that incur costs. The free Auto Scaling Group metrics
  (controlled by the `enabled_metrics` variable) are not affected by this setting.

  Default: false (CloudWatch Agent remains enabled for backward compatibility)
  EOF
  type        = bool
  default     = false
}

variable "manage_log_groups" {
  description = "Whether to manage the CloudWatch Log Group for the worker instances. If false, the log group must be managed by the caller."
  type        = bool
  default     = true
}
