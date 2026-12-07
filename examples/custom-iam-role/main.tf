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
      TestCase = "CustomIAMRole"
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

data "aws_partition" "current" {}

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

resource "random_pet" "this" {}

resource "aws_iam_role" "this" {
  name = random_pet.this.id

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = "sts:AssumeRole"
        Effect = "Allow"
        Principal = {
          Service = "ec2.${data.aws_partition.current.dns_suffix}"
        }
      },
    ]
  })
}

resource "aws_iam_role_policy_attachment" "attachment" {
  for_each = toset([
    "arn:aws:iam::aws:policy/AutoScalingReadOnlyAccess",
    "arn:aws:iam::aws:policy/CloudWatchAgentServerPolicy",
    "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
  ])
  role       = aws_iam_role.this.name
  policy_arn = each.key
}

#### Spacelift worker pool ####

module "this" {
  source = "../../"

  worker_pool_id   = random_string.worker_pool_id.id
  worker_comms_url = "https://app.spacelift.io"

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

  create_iam_role      = false
  custom_iam_role_name = aws_iam_role.this.name

  manage_log_groups = false
}
