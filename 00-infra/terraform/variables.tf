variable "aws_region" {
  description = "AWS region where the cluster infrastructure will be deployed."
  type        = string
  default     = "ap-south-1"
}

variable "project_name" {
  description = "Project identifier used for resource naming and tagging."
  type        = string
  default     = "retail-k8s"
}

variable "environment" {
  description = "Deployment environment name (e.g., dev, staging, prod)."
  type        = string
  default     = "dev"
}

variable "managed_by" {
  description = "Tool or team managing these resources, applied as a resource tag."
  type        = string
  default     = "terraform"
}

variable "vpc_cidr" {
  description = "CIDR block for the cluster VPC (must not overlap with Pod or Service CIDRs)."
  type        = string
  default     = "10.0.0.0/16"
}

variable "public_subnet_cidrs" {
  description = "List of two public subnet CIDRs spanning two availability zones for NLB and nodes."
  type        = list(string)
  default     = ["10.0.1.0/24", "10.0.2.0/24"]

  validation {
    condition     = length(var.public_subnet_cidrs) >= 2
    error_message = "At least two public subnet CIDRs are required for multi-AZ NLB placement."
  }
}

variable "ssh_key_name" {
  description = "Optional existing EC2 key pair name. When null, Terraform generates a new SSH key pair and registers it with AWS."
  type        = string
  default     = null
}

variable "ssh_private_key_path" {
  description = "Local filesystem path where the generated SSH private key (.pem) is written when ssh_key_name is null."
  type        = string
  default     = null
}

variable "ssh_allowed_cidr" {
  description = "CIDR block allowed to SSH (TCP 22) into cluster EC2 nodes. Restrict to your IP/32 in production."
  type        = string
  default     = "0.0.0.0/0"
}

variable "api_allowed_cidr" {
  description = "CIDR block allowed to reach the Kubernetes API server (TCP 6443) externally."
  type        = string
  default     = "0.0.0.0/0"
}

variable "ingress_allowed_cidr" {
  description = "CIDR block allowed to reach Kong NodePorts (30080/30443) directly and via NLB client IP preservation."
  type        = string
  default     = "0.0.0.0/0"
}

variable "control_plane_instance_type" {
  description = "EC2 instance type for the Kubernetes control plane node (ARM64 Graviton2)."
  type        = string
  default     = "t4g.medium"
}

variable "worker_instance_type" {
  description = "EC2 instance type for Kubernetes worker nodes (ARM64 Graviton2)."
  type        = string
  default     = "t4g.large"
}

variable "imds_hop_limit" {
  description = "IMDSv2 HTTP PUT response hop limit. Set to 3 so containerized EBS CSI controller pods behind Cilium's veth/eBPF path can retrieve IAM credentials."
  type        = number
  default     = 3

  validation {
    condition     = var.imds_hop_limit >= 1 && var.imds_hop_limit <= 64
    error_message = "imds_hop_limit must be between 1 and 64."
  }
}

variable "enable_ssm_access" {
  description = "Attach AmazonSSMManagedInstanceCore to the node IAM role for AWS SSM Session Manager access."
  type        = bool
  default     = true
}

variable "enable_auto_bootstrap" {
  description = "Automatically upload and execute 00-infra/scripts on k8s-cp-1 and k8s-worker-{1,2,3} after EC2 instances boot."
  type        = bool
  default     = true
}
