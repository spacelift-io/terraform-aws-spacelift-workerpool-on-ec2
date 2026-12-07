terraform {
  required_providers {
    # HashiCorp's release signing keys were reported stolen on 2026-12-05. Take only releases from before the keys could have been exposed.
    aws = {
      source  = "hashicorp/aws"
      version = "6.74.0"
    }

    random = {
      source  = "hashicorp/random"
      version = "3.9.1"
    }

    # The worker pool module uses these providers. Pin them for the same reason as aws.
    external = {
      source  = "hashicorp/external"
      version = "2.4.2"
    }

    http = {
      source  = "hashicorp/http"
      version = "3.6.3"
    }

    null = {
      source  = "hashicorp/null"
      version = "3.3.2"
    }
  }
}

provider "aws" {
  region = "eu-west-1"

  default_tags {
    tags = {
      TfModule = "terraform-aws-spacelift-workerpool-on-ec2"
      TestCase = "SelfHosted"
    }
  }
}

data "aws_vpc" "this" {
  default = true
}

data "aws_security_group" "this" {
  name   = "default"
  vpc_id = data.aws_vpc.this.id
}

data "aws_subnets" "this" {
  filter {
    name   = "vpc-id"
    values = [data.aws_vpc.this.id]
  }
}

resource "random_string" "worker_pool_id" {
  length  = 26
  numeric = true
  # Use special and override special to allow only uppercase letters and numbers
  # but exclude I, L, O, and U as it does not conform to the regex used by Spacelift
  special          = true
  override_special = "ABCDEFGHJKMNPQRSTVWXYZ"
  lower            = false
  upper            = false
}

#### Spacelift worker pool ####

module "this" {
  source = "../../"

  worker_pool_id = random_string.worker_pool_id.id

  env_vars = {
    SPACELIFT_TOKEN = {
      value     = "<token-here>"
      sensitive = true
    }
    SPACELIFT_POOL_PRIVATE_KEY = {
      value     = "<private-key-here>"
      sensitive = true
    }
  }

  security_groups = [data.aws_security_group.this.id]
  vpc_subnets     = data.aws_subnets.this.ids

  autoscaling_vpc_sg_ids  = [data.aws_security_group.this.id]
  autoscaling_vpc_subnets = data.aws_subnets.this.ids
  autoscaling_configuration = {
    max_create       = 2
    max_terminate    = 2
    scale_down_delay = 5 # minutes
  }
  spacelift_api_credentials = {
    api_key_endpoint = var.spacelift_api_key_endpoint
    api_key_id       = var.spacelift_api_key_id
    api_key_secret   = var.spacelift_api_key_secret
  }

  worker_comms_url = var.spacelift_api_key_endpoint

  selfhosted_configuration = {
    s3_uri                         = "s3://example-bucketname1234/spacelift-launcher"
    run_launcher_as_spacelift_user = true
    http_proxy_config              = "http://proxy.example.com:3128"
    https_proxy_config             = "https://proxy.example.com:3128"
    no_proxy_config                = ".spacelift.io"
    ca_certificates = [<<-EOT
-----BEGIN CERTIFICATE-----
MIIBhTCCASsCFDEycCnpoCYvsElGGeGrNH1mhxx2MAoGCCqGSM49BAMCMEUxCzAJ
BgNVBAYTAkFVMRMwEQYDVQQIDApTb21lLVN0YXRlMSEwHwYDVQQKDBhJbnRlcm5l
dCBXaWRnaXRzIFB0eSBMdGQwHhcNMjUwMzA3MTcyODI5WhcNMjYwMzA3MTcyODI5
WjBFMQswCQYDVQQGEwJBVTETMBEGA1UECAwKU29tZS1TdGF0ZTEhMB8GA1UECgwY
SW50ZXJuZXQgV2lkZ2l0cyBQdHkgTHRkMFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcD
QgAEUdHbvH91M4hEL4V1pOXL8eobQoDT5L9nZh+5jmaNzPINun3IpofSwC6KxKzE
Jy9VCLzzJiFRUBkIGRShSeJnwDAKBggqhkjOPQQDAgNIADBFAiAEio4uC9+a1H4T
ca5cZMOavr6J9vWz5bJeWA91hyUcUQIhANV9ZlN/AzYo65rDDAXApyQBIzDSstzY
DjoEumHytQOs
-----END CERTIFICATE-----
EOT
    ]
    power_off_on_error = true
  }

  instance_refresh = {
    strategy = "Rolling"
    preferences = {
      instance_warmup        = 60
      min_healthy_percentage = 50
      max_healthy_percentage = 100
    }
    triggers = ["tag"]
  }

  manage_log_groups = false
}
