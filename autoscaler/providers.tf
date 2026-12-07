terraform {
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 6.0.0"
    }

    external = {
      source  = "hashicorp/external"
      version = ">= 2.0.0"
    }

    # The autoscaler reads response_body and status_code, which came in 3.0.0.
    http = {
      source  = "hashicorp/http"
      version = ">= 3.0.0"
    }

    null = {
      source  = "hashicorp/null"
      version = ">= 3.0.0"
    }
  }
}
