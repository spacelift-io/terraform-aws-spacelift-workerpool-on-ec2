# ☁️ Terraform AWS Spacelift Workerpool On EC2

Terraform module for deploying a Spacelift worker pool on AWS EC2 using an autoscaling group.

This module supports both SaaS and self-hosted Spacelift deployments, and can optionally deploy [a Lambda function](https://github.com/spacelift-io/ec2-workerpool-autoscaler) to auto-scale the worker pool based on queue length.

## 📋 Features

- Deploy Spacelift worker pools on EC2 instances with autoscaling
- Support for both SaaS and self-hosted Spacelift deployments
- HTTP long-poll worker communication over outbound HTTPS by default
- Automatically uses the FedRAMP worker image for FedRAMP worker pools
- Optional autoscaling based on worker pool queue length
- Secure storage of credentials using AWS Secrets Manager
- Support for ARM64 instances for cost optimization
- Spot instance support for significant cost savings (up to 90%)
- Instance lifecycle management with worker draining
- Configurable instance types, volume sizes, and more
- Deploy into a region other than the provider's with the `region` variable
- "Bring Your Own" (BYO) options for SSM parameters and Secrets Manager

## 🛠️ Usage

### Generic Example

Here's a basic example of how to use this module:

```hcl
terraform {
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }
}

provider "aws" {
  region = "us-west-1"
}

module "spacelift_workerpool" {
  source = "github.com/spacelift-io/terraform-aws-spacelift-workerpool-on-ec2?ref=v9.0.0"

  env_vars = {
    SPACELIFT_TOKEN = {
      value     = var.worker_pool_config
      sensitive = true
    }
    SPACELIFT_POOL_PRIVATE_KEY = {
      value     = var.worker_pool_private_key
      sensitive = true
    }
    SPACELIFT_SENSITIVE_OUTPUT_UPLOAD_ENABLED = {
      value = "true"
    }
  }

  min_size        = 1
  max_size        = 5
  worker_pool_id  = var.worker_pool_id
  security_groups = var.security_groups
  vpc_subnets     = var.subnets
}
```

### Deploying to a different region

By default, the worker pool is created in the region of the `aws` provider. Set `region` to deploy it somewhere else. The VPC subnets and security groups you pass in must be in that region, so look them up with a provider configured for it:

```hcl
provider "aws" {
  region = "eu-west-1"
}

provider "aws" {
  alias  = "worker_pool"
  region = "us-east-1"
}

data "aws_vpc" "worker_pool" {
  provider = aws.worker_pool
  default  = true
}

data "aws_security_group" "worker_pool" {
  provider = aws.worker_pool
  name     = "default"
  vpc_id   = data.aws_vpc.worker_pool.id
}

data "aws_subnets" "worker_pool" {
  provider = aws.worker_pool
  filter {
    name   = "vpc-id"
    values = [data.aws_vpc.worker_pool.id]
  }
}

module "spacelift_workerpool" {
  source = "github.com/spacelift-io/terraform-aws-spacelift-workerpool-on-ec2?ref=v9.3.0"

  region           = "us-east-1"
  worker_pool_id   = var.worker_pool_id
  worker_comms_url = "https://app.spacelift.io"
  env_vars = {
    SPACELIFT_TOKEN = {
      value     = var.worker_pool_config
      sensitive = true
    }
    SPACELIFT_POOL_PRIVATE_KEY = {
      value     = var.worker_pool_private_key
      sensitive = true
    }
  }

  vpc_subnets     = data.aws_subnets.worker_pool.ids
  security_groups = [data.aws_security_group.worker_pool.id]
}
```

Things to keep in mind when deploying to another region:

- Each region needs its own worker pool, with its own `worker_pool_id`. IAM role names are account-wide, so `base_name` must also be unique per pool if you set it.
- The Spacelift AMI is looked up in `region`. If you set `ami_id`, it must be an AMI in that region.
- A `secure_env_vars_kms_key_id`, if set, must be a key in `region`.

### Other Examples

For more examples covering specific use cases, please see the [examples directory](./examples/):

- [AMD64 deployment](./examples/amd64/)
- [ARM64 deployment](./examples/arm64/)
- [Spot instances for cost optimization](./examples/spot-instances/)
- [HTTP long-poll worker communication](./examples/http-long-poll/)
- [Plain and sensitive environment variables](./examples/env-vars/)
- [Environment variables from existing secrets](./examples/secret-env-var-arns/)
- [Autoscaler configuration](./examples/autoscaler/)
- [Custom S3 package for autoscaler](./examples/autoscaler-custom-s3-package/)
- [Custom CA bundle for the autoscaler](./examples/autoscaler-ca-bundle/)
- [Custom EBS throughput for the autoscaler](./examples/autoscaler-custom-ebs-throughput/)
- [Separate lifecycle hook for the autoscaler](./examples/autoscaler-separate-lifecycle-hook/)
- [BYO SSM and Secrets Manager](./examples/byo-ssm-secretsmanager-with-autoscaling-and-lifecycle/)
- [Extra IAM statements](./examples/extra-iam-statements/)
- [Custom IAM role](./examples/custom-iam-role/)
- [Self-hosted deployment](./examples/self-hosted/)
- [Self-hosted deployment with the launcher from the downloads CDN](./examples/self-hosted-launcher-version/)
- [Self-hosted deployment with VPC-attached autoscaler](./examples/self-hosted-vpc-autoscaler/)
- [Worker pool in a region other than the provider's](./examples/region/)

## 🔑 Credentials & Environment Variables

### Using `env_vars` (Recommended)

Environment variables whose values Terraform handles — for EC2 workers, the autoscaler Lambda, and the lifecycle manager Lambda — are passed through a single `env_vars` variable. Each entry supports two kinds of values:

```hcl
env_vars = {
  # 1. Plain value — visible in Terraform state, passed as-is.
  LOG_LEVEL = {
    value = "info"
  }

  # 2. Sensitive value — redacted in plan/apply output, stored in
  #    AWS Secrets Manager and fetched by EC2 workers at startup.
  SPACELIFT_TOKEN = {
    value     = var.worker_pool_config
    sensitive = true
  }
  SPACELIFT_POOL_PRIVATE_KEY = {
    value     = var.worker_pool_private_key
    sensitive = true
  }
}
```

To pass a value that already lives in Secrets Manager, use the separate `secret_env_var_arns` variable — a map of env var name to secret ARN. Terraform never reads the value, and the ARNs may be resource-computed:

```hcl
secret_env_var_arns = {
  DB_PASSWORD = aws_secretsmanager_secret.db_password.arn
}
```

See the [secret env var ARNs example](./examples/secret-env-var-arns/) for a full configuration.

**How each kind is handled per component:**

| Kind | EC2 workers | Autoscaler Lambda | Lifecycle manager Lambda |
|---|---|---|---|
| `env_vars` entry with `value` | Stored in Secrets Manager bundle, exported at boot | Direct env var | Direct env var |
| `env_vars` entry with `value` + `sensitive = true` | Stored in Secrets Manager bundle, exported at boot | Own Secrets Manager secret + `NAME_SECRET_ARN` env var | Own Secrets Manager secret + `NAME_SECRET_ARN` env var |
| `secret_env_var_arns` entry | Fetched individually at boot via `aws secretsmanager get-secret-value` | `NAME_SECRET_ARN` env var + IAM access | `NAME_SECRET_ARN` env var + IAM access |

> Note: `sensitive` `env_vars` entries and `secret_env_var_arns` currently take effect on **EC2 workers only**. The Lambdas receive the `NAME_SECRET_ARN` env vars and IAM access, but don't resolve arbitrary secret env vars yet, so for them these are placeholders. This does not affect their operation — they authenticate with the Spacelift API key, delivered separately via SSM. Plain `env_vars` work on all components.

Values in `env_vars` may reference resources created in the same run (for example `spacelift_worker_pool.this.config`) — the module derives its resource counts from the entry names, never from the values, so the plan stays resolvable.

> ❗️ Previous versions of this module used separate `secure_env_vars` and `autoscaler_extra_env` variables. These have been replaced by `env_vars`. The `configuration` variable remains available for non-env-var user data.

## 🏠 Self-hosted launcher

For self-hosted Spacelift, the launcher binary must match your self-hosted version. There are two
ways to get it onto the workers, set through `selfhosted_configuration`:

- `launcher_version` (recommended): the instance downloads the launcher for that version from
  `https://downloads.spacelift.io/deploy/<version>/`, picks the binary for its architecture,
  and verifies its GPG signature and checksum before running it. Bump the version when you upgrade
  Spacelift. Set `launcher_fips = true` for the FIPS 140 build. Instances need outbound HTTPS access
  to `downloads.spacelift.io` and to `keys.openpgp.org`, where the Spacelift self-hosted public key
  is published.
- `s3_uri`: you upload the launcher from the self-hosted release archive to your own S3 bucket on
  every upgrade, and the instance copies it from there. Use this when the instances can't reach
  `downloads.spacelift.io` or `keys.openpgp.org`.

```hcl
selfhosted_configuration = {
  launcher_version = "v6.4.3"
}
```

## 🌐 Worker Communication

Starting with v9.0.0, workers use HTTP long-polling by default. The module exports `SPACELIFT_WORKER_COMMS_PROTOCOL=poll` and `SPACELIFT_WORKER_COMMS_URL` to the launcher. This replaces the deprecated MQTT transport and means workers only need outbound HTTPS access to the Spacelift server for worker communication.

`worker_comms_url` is **required** whenever the protocol is `poll`, and the plan fails if it is not set. Use `https://app.spacelift.io` for EU SaaS, `https://app.us.spacelift.io` for US SaaS, or the base URL provided for your self-hosted or FedRAMP Spacelift environment.

This default change is **breaking** because existing worker pools switch transports on their next instance replacement. Ensure outbound HTTPS access to the communication URL before upgrading. To temporarily remain on MQTT during migration, set `worker_comms_protocol = "mqtt"`. See the [v8.x to v9.0 upgrade guide](./docs/upgrade/v8.x-to-v9.0.md) for details.

### Host setup with `pre_launch_user_data`

`pre_launch_user_data` is a shell script that runs as root during instance boot,
before the launcher starts. Use it to install packages that aren't in the worker
AMI:

```hcl
pre_launch_user_data = <<-EOT
  dnf install -y git
EOT
```

It runs after the custom CA certificates are installed, so package downloads work
behind a TLS-inspecting proxy, and before the `spacelift` user takes ownership of
`/opt/spacelift`. If it fails, the instance powers off and the ASG replaces it
(unless `selfhosted_configuration.power_off_on_error` is `false`).

Environment variables exported here don't reach the launcher - use `env_vars` for
secrets and `configuration` for plain ones.

> [!NOTE]
> Runs execute inside a container, so a package installed here is available to the
> host, not to your Terraform runs. If you need a tool during a run, put it in a
> custom runner image instead.

### Using "Bring Your Own" (BYO) Variables

Alternatively, you can use the BYO variables to provide your own pre-created AWS Secrets Manager and SSM resources:

```hcl
byo_secretsmanager = {
  name = aws_secretsmanager_secret.my_secret.name
  arn  = aws_secretsmanager_secret.my_secret.arn
  keys = [
    "SPACELIFT_TOKEN",
    "SPACELIFT_POOL_PRIVATE_KEY"
  ]
}

byo_ssm = {
  name = aws_ssm_parameter.api_key.name
  arn  = aws_ssm_parameter.api_key.arn
}
```

#### Important: Mutual Exclusivity

> ⚠️ **Important:** `byo_secretsmanager` and `env_vars` entries with plain/sensitive `value`s are mutually exclusive — use one or the other to manage the EC2 worker secret bundle.
>
> - Use `env_vars` when you want the module to manage your Secrets Manager resources
> - Use `byo_secretsmanager` when you have pre-existing Secrets Manager resources or need more control
> - `secret_env_var_arns` entries (referencing external secrets) are always compatible with `byo_secretsmanager`

Similarly, when using `byo_ssm` for the autoscaler API credentials, you should not provide `api_key_secret` in the `spacelift_api_credentials` object, as these are mutually exclusive ways to provide the same information:

```hcl
# Either use this:
byo_ssm = {
  name = aws_ssm_parameter.api_key.name
  arn  = aws_ssm_parameter.api_key.arn
}

# Or use this:
spacelift_api_credentials = {
  api_key_endpoint = var.spacelift_api_key_endpoint
  api_key_id       = var.spacelift_api_key_id
  api_key_secret   = var.spacelift_api_key_secret  # This conflicts with byo_ssm
}

# But not both for the same credentials
```

## 🔄 Autoscaling

This module can optionally deploy a Lambda function that automatically scales the worker pool based on the number of pending jobs in the Spacelift queue.

### How It Works

1. The autoscaler periodically analyzes:
   - Number of schedulable runs waiting in the Spacelift queue
   - Number of idle worker instances
   - Current EC2 instance count
   - Auto-scaling group constraints (min/max size)

2. Scaling behavior:
   - When more schedulable runs than idle workers exist, it scales up the ASG
   - When more idle workers than schedulable runs exist, it safely scales down:
     - Drains workers before termination
     - Verifies workers are not busy
     - Prioritizes terminating oldest instances first

3. Configuration options:
   - Polling interval (how often the autoscaler checks the queue)
   - Scale-in and scale-out cooldown periods
   - Maximum instances to add/remove per scaling event
   - Minimum number of idle workers to maintain

To enable autoscaling, provide the `autoscaling_configuration` and `spacelift_api_credentials` variables. See the [autoscaler example](./examples/autoscaler/) for a complete configuration.

## 🔄 Instance Lifecycle Management

This module includes a lifecycle management feature that ensures graceful termination of worker instances during instance refresh operations.

### How It Works

1. When an instance is scheduled for replacement during an instance refresh:
   - The ASG lifecycle hook pauses the termination process
   - A message is sent to an SQS queue
   - The lifecycle manager Lambda function processes the message

2. The lifecycle manager:
   - Identifies the specific worker in the pool based on instance ID
   - Makes API calls to Spacelift to set the worker to "drain" mode
   - Waits for the worker to complete any running jobs
   - Once the worker is idle, completes the lifecycle hook to allow termination

3. Benefits:
   - Prevents interruption of running jobs during instance refresh events
   - Ensures smooth worker replacement with zero job interruption
   - Works specifically for instance refresh operations, not regular scale-in events (which are handled by the autoscaler)

To enable lifecycle management, provide the `spacelift_api_credentials` variable and configure the `instance_refresh` variable. See the [BYO SSM and Secrets Manager with Autoscaling and Lifecycle example](./examples/byo-ssm-secretsmanager-with-autoscaling-and-lifecycle/) for a complete configuration.

> ℹ️ The hook is created as an initial lifecycle hook on the ASG. To add it to an existing ASG that has none yet without replacing the ASG, set `separate_lifecycle_hook = true`. See the [v7.x to v8.0 upgrade guide](./docs/upgrade/v7.x-to-v8.0.md).

## 💰 Spot Instances for Cost Optimization

This module supports AWS Spot Instances, which can provide significant cost savings (up to 90%) compared to On-Demand instances. Spot instances use spare AWS capacity and are ideal for fault-tolerant and flexible workloads.

> ⚠️ Spot instances are **NOT recommended for critical workloads** as they can be interrupted with only 2 minutes notice, potentially causing:
> - Incomplete or corrupted Terraform state
> - Failed deployments leaving infrastructure in inconsistent state
> - Loss of work-in-progress for long-running operations

### How to Enable Spot Instances

Configure spot instances using the `instance_market_options` variable:

```hcl
module "spacelift_workerpool" {
  source = "github.com/spacelift-io/terraform-aws-spacelift-workerpool-on-ec2?ref=v9.0.0"

  # ... other configuration ...

  # Enable spot instances
  instance_market_options = {
    market_type = "spot"
    # spot_options = {
    #  spot_instance_type             = "one-time"
    #  instance_interruption_behavior = "terminate"
    # }
  }
}
```

### Configuration Options

- **max_price** (Optional): Maximum hourly price you're willing to pay. AWS recommends omitting this to use current Spot pricing, as setting a lower price can increase interruption frequency.
- **spot_instance_type**: Use `"one-time"` for Auto Scaling Groups (recommended) or `"persistent"` for individual instances.
- **instance_interruption_behavior**: How instances behave when interrupted - `"terminate"` (default), `"stop"`, or `"hibernate"`. For AutoScaling Groups, it's recommended to use `"terminate"`, as the ASG handles replacements automatically.

These options use sensible defaults when omitted, so explicit configuration is typically unnecessary.

Use the [AWS EC2 Spot Instance Advisor](https://aws.amazon.com/ec2/spot/instance-advisor/) to select cost-effective instance types and understand interruption rates.

### Graceful Spot Instance Interruption Handling

The Spacelift worker includes built-in spot instance interruption detection to minimize job disruption:

- **Automatic Monitoring**: The worker polls the EC2 Instance Metadata Service for spot interruption notices
- **Graceful Shutdown**: When an interruption is detected, the worker:
  - Exits immediately if idle (no active runs)
  - If processing a run, allows the current run to finish without cancellation, then shuts down gracefully
  - **Important**: If the run doesn't complete within the 2-minute interruption grace period, the run will be abruptly terminated and crash

**Reference**: [AWS Spot Instance Termination Notices](https://docs.aws.amazon.com/AWSEC2/latest/UserGuide/spot-instance-termination-notices.html)

For a complete example, see the [spot instances example](./examples/spot-instances/).

## 📊 CloudWatch Agent Cost Management

The Spacelift worker AMI comes with the CloudWatch Agent pre-installed and enabled by default. This agent collects detailed, process-level metrics (e.g. per-process CPU and memory usage, fine-grained disk and network stats — see the [CloudWatch Agent metrics reference](https://docs.aws.amazon.com/AmazonCloudWatch/latest/monitoring/metrics-collected-by-CloudWatch-agent.html#linux-metrics-enabled-by-CloudWatch-agent)) as well as Spacelift-specific custom metrics configured in the AMI, which are sent to CloudWatch as custom metrics.

**Note**: Standard EC2 instance metrics such as CPU utilization, network I/O, and disk I/O are reported by the EC2 hypervisor and remain visible in CloudWatch regardless of whether the CloudWatch Agent is enabled or disabled.

### Cost Implications

While CloudWatch metrics provide valuable observability, they can incur significant costs:
- CloudWatch custom metrics are charged per metric per month
- For some use cases, the cost of CloudWatch metrics can exceed the cost of the EC2 instances themselves
- This is separate from the free Auto Scaling Group metrics (controlled by the `enabled_metrics` variable)

### Disabling the CloudWatch Agent

If you don't need detailed instance-level metrics, you can disable the CloudWatch Agent to reduce costs:

```hcl
module "spacelift_workerpool" {
  source = "github.com/spacelift-io/terraform-aws-spacelift-workerpool-on-ec2?ref=v9.0.0"

  # ... other configuration ...

  # Disable CloudWatch Agent to reduce costs
  disable_cloudwatch_agent = true
}
```

When `disable_cloudwatch_agent` is set to `true`:
1. The CloudWatch Agent service is stopped and disabled on instance startup
2. The `CloudWatchAgentServerPolicy` IAM policy is not attached to the instance role
3. No detailed process-level or Spacelift custom metrics are collected or sent to CloudWatch (standard EC2 hypervisor metrics such as CPU utilization remain visible)

**Note**: This setting only affects the CloudWatch Agent. The free Auto Scaling Group metrics (like GroupDesiredCapacity, GroupInServiceInstances, etc.) configured via the `enabled_metrics` variable are not affected.

### Default Behavior

For backward compatibility, the CloudWatch Agent remains **enabled by default** (`disable_cloudwatch_agent = false`). Existing deployments will continue to work as before unless you explicitly set this variable to `true`.

### Log group names

The worker AMI hardcodes the names of its CloudWatch Log Groups (`spacelift-info.log` and `spacelift-errors.log`), so worker pools in the same AWS account and region share them. Only one of them can manage the groups (`manage_log_groups = true`, the default); the others set `manage_log_groups = false`.

To give each pool its own groups instead, set `log_group_name_prefix`:

```hcl
module "spacelift_workerpool" {
  source = "github.com/spacelift-io/terraform-aws-spacelift-workerpool-on-ec2?ref=v9.6.0"

  # ... other configuration ...

  # Creates my-pool/spacelift-info.log and my-pool/spacelift-errors.log
  log_group_name_prefix = "my-pool/"
}
```

At boot, the instance prefixes the log group names in the CloudWatch Agent configuration of the AMI and reloads the agent. This needs the agent to be enabled (`disable_cloudwatch_agent = false`) and an AMI that ships the configuration at `/opt/aws/amazon-cloudwatch-agent/bin/config.json`, as the default one does. The agent can create the unprefixed groups before the rewrite happens; the module does not manage those.

## Default AMI

The default AMI used by this module comes from the [spacelift-worker-image](https://github.com/spacelift-io/spacelift-worker-image) repository. You can find the full list of AMIs on the [releases](https://github.com/spacelift-io/spacelift-worker-image/releases) page.

## ARM-based AMI

You can use an ARM-based AMI by setting the `ami_architecture` to `arm64`, or the `ami_id` variable to an arm64 AMI, and `ec2_instance_type` to an ARM-based instance type (e.g. `t4g.micro`).

We recommend using [Spacelift AMIs](https://github.com/spacelift-io/spacelift-worker-image/releases) because they come with every required tool preinstalled.

>❗️ If you use [custom runner images](https://docs.spacelift.io/concepts/stack/stack-settings.html#runner-image), make sure they support ARM. The default Spacelift images do support it.

## Module Registries

This module is also available [on the OpenTofu registry](https://search.opentofu.org/module/spacelift-io/spacelift-workerpool-on-ec2/aws/latest) where you can browse the input and output variables.
