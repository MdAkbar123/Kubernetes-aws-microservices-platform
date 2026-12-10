output "vpc_id" {
  description = "ID of the VPC hosting the Kubernetes cluster."
  value       = aws_vpc.main.id
}

output "public_subnet_ids" {
  description = "IDs of the public subnets across availability zones."
  value       = aws_subnet.public[*].id
}

output "iam_role_arn" {
  description = "ARN of the EC2 node IAM role with EBS CSI permissions."
  value       = aws_iam_role.k8s_node.arn
}

output "iam_instance_profile_name" {
  description = "Name of the IAM instance profile attached to all cluster nodes."
  value       = aws_iam_instance_profile.k8s_node.name
}

output "control_plane_public_ip" {
  description = "Public IPv4 address of k8s-cp-1."
  value       = aws_instance.k8s_nodes["k8s-cp-1"].public_ip
}

output "control_plane_private_ip" {
  description = "Private IPv4 address of k8s-cp-1."
  value       = aws_instance.k8s_nodes["k8s-cp-1"].private_ip
}

output "worker_public_ips" {
  description = "Map of worker node names to public IPv4 addresses."
  value = {
    for name, instance in aws_instance.k8s_nodes : name => instance.public_ip
    if local.nodes[name].role == "worker"
  }
}

output "worker_private_ips" {
  description = "Map of worker node names to private IPv4 addresses."
  value = {
    for name, instance in aws_instance.k8s_nodes : name => instance.private_ip
    if local.nodes[name].role == "worker"
  }
}

output "node_ips" {
  description = "Summary of all cluster EC2 instances with IPs, instance types, AZs, and roles."
  value = {
    for name, instance in aws_instance.k8s_nodes : name => {
      instance_id       = instance.id
      instance_type     = instance.instance_type
      availability_zone = instance.availability_zone
      public_ip         = instance.public_ip
      private_ip        = instance.private_ip
      role              = local.nodes[name].role
      workload          = local.nodes[name].workload
    }
  }
}

output "nlb_dns_name" {
  description = "Public DNS name of the internet-facing Network Load Balancer routing to Kong."
  value       = aws_lb.kong_nlb.dns_name
}

output "nlb_arn" {
  description = "ARN of the internet-facing Network Load Balancer."
  value       = aws_lb.kong_nlb.arn
}

output "ssh_key_name" {
  description = "Name of the EC2 key pair attached to the cluster instances."
  value       = local.create_ssh_key ? aws_key_pair.k8s_nodes[0].key_name : var.ssh_key_name
}

output "ssh_private_key_path" {
  description = "Path to the generated SSH private key (.pem) file (null when an existing ssh_key_name was provided)."
  value       = local.create_ssh_key ? local_sensitive_file.ssh_private_key[0].filename : null
}

output "ssh_commands" {
  description = "Ready-to-run SSH commands for each node after provisioning."
  value = {
    for name, instance in aws_instance.k8s_nodes : name => (
      local.create_ssh_key
      ? "ssh -i ${local_sensitive_file.ssh_private_key[0].filename} ubuntu@${instance.public_ip}"
      : "ssh ubuntu@${instance.public_ip}"
    )
  }
}

output "auto_bootstrap_enabled" {
  description = "Whether Terraform automatically ran 00-infra/scripts on the nodes."
  value       = var.enable_auto_bootstrap
}

output "kubeconfig_scp_command" {
  description = "Command to copy kubeconfig from k8s-cp-1 to your local workstation."
  value       = "scp -i ${local.ssh_private_key_path} ubuntu@${aws_instance.k8s_nodes["k8s-cp-1"].public_ip}:~/.kube/config ~/.kube/retail-k8s-config"
}
