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
      TestCase = "http-long-poll"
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
  length           = 26
  numeric          = true
  special          = true
  override_special = "ABCDEFGHJKMNPQRSTVWXYZ"
  lower            = false
  upper            = false
}

module "this" {
  source = "../../"

  worker_pool_id = random_string.worker_pool_id.id

  # HTTP long-polling is the default transport. worker_comms_url is required
  # when the protocol is "poll" and the plan fails without it. Use
  # https://app.us.spacelift.io for US-region SaaS, or the base URL of your
  # self-hosted or FedRAMP Spacelift server.
  worker_comms_url = "https://app.spacelift.io"

  # To temporarily remain on the deprecated MQTT transport during migration,
  # set the protocol to "mqtt"; worker_comms_url is then ignored.
  #
  # worker_comms_protocol = "mqtt"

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

  manage_log_groups = false
}
