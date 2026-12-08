data "aws_ami" "ubuntu_24_04_arm64" {
  most_recent = true
  owners      = ["099720109477"] # Canonical

  filter {
    name   = "name"
    values = ["ubuntu/images/hvm-ssd-gp3/ubuntu-noble-24.04-arm64-server-*"]
  }

  filter {
    name   = "virtualization-type"
    values = ["hvm"]
  }

  filter {
    name   = "architecture"
    values = ["arm64"]
  }
}

resource "aws_instance" "k8s_nodes" {
  for_each = local.nodes

  ami                    = data.aws_ami.ubuntu_24_04_arm64.id
  instance_type          = each.value.instance_type
  subnet_id              = aws_subnet.public[each.value.subnet_index].id
  key_name               = var.ssh_key_name
  source_dest_check      = false
  iam_instance_profile   = aws_iam_instance_profile.k8s_node.name
  vpc_security_group_ids = each.value.role == "control-plane" ? [aws_security_group.cluster_nodes.id, aws_security_group.control_plane.id] : [aws_security_group.cluster_nodes.id, aws_security_group.workers.id]

  root_block_device {
    volume_type           = "gp3"
    volume_size           = each.value.root_volume_size
    encrypted             = true
    delete_on_termination = true
  }

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = var.imds_hop_limit
  }

  user_data = <<-EOF
    #cloud-config
    hostname: ${each.key}
    preserve_hostname: true
    manage_etc_hosts: true
  EOF

  user_data_replace_on_change = false

  tags = merge(local.common_tags, {
    Name     = each.key
    Role     = each.value.role
    Workload = each.value.workload
  })
}
