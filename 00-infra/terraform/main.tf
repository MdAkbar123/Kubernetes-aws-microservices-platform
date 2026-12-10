terraform {
  required_version = ">= 1.5.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
    tls = {
      source  = "hashicorp/tls"
      version = "~> 4.0"
    }
    local = {
      source  = "hashicorp/local"
      version = "~> 2.0"
    }
  }
}

provider "aws" {
  region = var.aws_region

  default_tags {
    tags = local.common_tags
  }
}

locals {
  name_prefix = "${var.project_name}-${var.environment}"

  common_tags = {
    project     = var.project_name
    environment = var.environment
    managed_by  = var.managed_by
  }

  nodes = {
    "k8s-cp-1" = {
      role             = "control-plane"
      instance_type    = var.control_plane_instance_type
      root_volume_size = 30
      subnet_index     = 0
      workload         = "control-plane"
    }
    "k8s-worker-1" = {
      role             = "worker"
      instance_type    = var.worker_instance_type
      root_volume_size = 40
      subnet_index     = 0
      workload         = "general"
    }
    "k8s-worker-2" = {
      role             = "worker"
      instance_type    = var.worker_instance_type
      root_volume_size = 40
      subnet_index     = 1
      workload         = "general"
    }
    "k8s-worker-3" = {
      role             = "worker"
      instance_type    = var.worker_instance_type
      root_volume_size = 50
      subnet_index     = 1
      workload         = "database"
    }
  }

  ingress_worker_names = toset(["k8s-worker-1", "k8s-worker-2"])

  nlb_listeners = {
    http = {
      listener_port = 80
      target_port   = 30080
    }
    https = {
      listener_port = 443
      target_port   = 30443
    }
  }
}
