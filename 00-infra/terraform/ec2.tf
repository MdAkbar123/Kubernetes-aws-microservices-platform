locals {
  create_ssh_key       = try(trimspace(var.ssh_key_name), "") == ""
  ssh_private_key_path = pathexpand(coalesce(var.ssh_private_key_path, "${path.module}/${local.name_prefix}-key.pem"))
  ssh_private_key_pem = local.create_ssh_key ? tls_private_key.ssh[0].private_key_pem : (
    try(trimspace(var.ssh_private_key_path), "") != "" ? file(pathexpand(var.ssh_private_key_path)) : null
  )
  scripts_dir   = abspath("${path.module}/../scripts")
  join_env_file = "/tmp/${local.name_prefix}-kubeadm-join.env"
  worker_nodes  = { for name, cfg in local.nodes : name => cfg if cfg.role == "worker" }
}

resource "tls_private_key" "ssh" {
  count = local.create_ssh_key ? 1 : 0

  algorithm = "RSA"
  rsa_bits  = 4096
}

resource "aws_key_pair" "k8s_nodes" {
  count = local.create_ssh_key ? 1 : 0

  key_name   = "${local.name_prefix}-key"
  public_key = tls_private_key.ssh[0].public_key_openssh

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-key"
  })
}

resource "local_sensitive_file" "ssh_private_key" {
  count = local.create_ssh_key ? 1 : 0

  content         = tls_private_key.ssh[0].private_key_pem
  filename        = local.ssh_private_key_path
  file_permission = "0400"
}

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
  key_name               = local.create_ssh_key ? aws_key_pair.k8s_nodes[0].key_name : var.ssh_key_name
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

# ------------------------------------------------------------------------------
# Automated Cluster Bootstrap (Control Plane + 2 General Workers + 1 DB Worker)
# ------------------------------------------------------------------------------
resource "terraform_data" "node_prep" {
  for_each = var.enable_auto_bootstrap ? local.nodes : {}

  depends_on = [
    aws_instance.k8s_nodes,
    aws_route_table_association.public,
  ]

  triggers_replace = [
    aws_instance.k8s_nodes[each.key].id,
    filemd5("${local.scripts_dir}/01-common-node-prep.sh"),
  ]

  lifecycle {
    precondition {
      condition     = local.create_ssh_key || try(trimspace(var.ssh_private_key_path), "") != ""
      error_message = "When ssh_key_name is set and enable_auto_bootstrap is true, ssh_private_key_path must also be provided so Terraform can SSH to the nodes."
    }
  }

  connection {
    type        = "ssh"
    user        = "ubuntu"
    host        = aws_instance.k8s_nodes[each.key].public_ip
    private_key = local.ssh_private_key_pem
    timeout     = "5m"
  }

  provisioner "file" {
    source      = "${local.scripts_dir}/01-common-node-prep.sh"
    destination = "/tmp/01-common-node-prep.sh"
  }

  provisioner "remote-exec" {
    inline = [
      "cloud-init status --wait >/dev/null 2>&1 || true",
      "mkdir -p /home/ubuntu/scripts",
      "mv -f /tmp/01-common-node-prep.sh /home/ubuntu/scripts/01-common-node-prep.sh",
      "chmod +x /home/ubuntu/scripts/01-common-node-prep.sh",
      "sudo /home/ubuntu/scripts/01-common-node-prep.sh",
    ]
  }
}

resource "terraform_data" "init_control_plane" {
  count = var.enable_auto_bootstrap ? 1 : 0

  depends_on = [
    terraform_data.node_prep,
    local_sensitive_file.ssh_private_key,
  ]

  triggers_replace = [
    aws_instance.k8s_nodes["k8s-cp-1"].id,
    filemd5("${local.scripts_dir}/02-init-control-plane.sh"),
  ]

  connection {
    type        = "ssh"
    user        = "ubuntu"
    host        = aws_instance.k8s_nodes["k8s-cp-1"].public_ip
    private_key = local.ssh_private_key_pem
    timeout     = "5m"
  }

  provisioner "file" {
    source      = "${local.scripts_dir}/02-init-control-plane.sh"
    destination = "/tmp/02-init-control-plane.sh"
  }

  provisioner "remote-exec" {
    inline = [
      "mkdir -p /home/ubuntu/scripts",
      "mv -f /tmp/02-init-control-plane.sh /home/ubuntu/scripts/02-init-control-plane.sh",
      "chmod +x /home/ubuntu/scripts/02-init-control-plane.sh",
      "sudo /home/ubuntu/scripts/02-init-control-plane.sh",
    ]
  }

  provisioner "local-exec" {
    interpreter = ["bash", "-c"]
    command     = <<-EOT
      set -euo pipefail
      umask 077
      JOIN_CMD=""
      for attempt in 1 2 3 4 5; do
        if JOIN_CMD="$(ssh -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=15 -i "${local.ssh_private_key_path}" "ubuntu@${aws_instance.k8s_nodes["k8s-cp-1"].public_ip}" "sudo kubeadm token create --print-join-command")"; then
          break
        fi
        sleep 3
      done

      ENDPOINT="$(awk '{for(i=1;i<=NF;i++) if($i=="join"){print $(i+1); exit}}' <<< "$${JOIN_CMD}")"
      TOKEN="$(awk '{for(i=1;i<=NF;i++) if($i=="--token"){print $(i+1); exit}}' <<< "$${JOIN_CMD}")"
      CA_HASH="$(awk '{for(i=1;i<=NF;i++) if($i=="--discovery-token-ca-cert-hash"){print $(i+1); exit}}' <<< "$${JOIN_CMD}")"

      if [[ -z "$${ENDPOINT}" || -z "$${TOKEN}" || -z "$${CA_HASH}" ]]; then
        echo "ERROR: Failed to parse kubeadm join command from control plane: $${JOIN_CMD}" >&2
        exit 1
      fi

      printf 'ENDPOINT=%q\nTOKEN=%q\nCA_HASH=%q\n' "$${ENDPOINT}" "$${TOKEN}" "$${CA_HASH}" > "${local.join_env_file}"
    EOT
  }
}

resource "terraform_data" "join_workers" {
  for_each = var.enable_auto_bootstrap ? local.worker_nodes : {}

  depends_on = [
    terraform_data.init_control_plane,
    local_sensitive_file.ssh_private_key,
  ]

  triggers_replace = [
    aws_instance.k8s_nodes[each.key].id,
    aws_instance.k8s_nodes["k8s-cp-1"].id,
    filemd5("${local.scripts_dir}/03-join-worker.sh"),
  ]

  connection {
    type        = "ssh"
    user        = "ubuntu"
    host        = aws_instance.k8s_nodes[each.key].public_ip
    private_key = local.ssh_private_key_pem
    timeout     = "5m"
  }

  provisioner "file" {
    source      = "${local.scripts_dir}/03-join-worker.sh"
    destination = "/tmp/03-join-worker.sh"
  }

  provisioner "remote-exec" {
    inline = [
      "mkdir -p /home/ubuntu/scripts",
      "mv -f /tmp/03-join-worker.sh /home/ubuntu/scripts/03-join-worker.sh",
      "chmod +x /home/ubuntu/scripts/03-join-worker.sh",
    ]
  }

  provisioner "local-exec" {
    interpreter = ["bash", "-c"]
    command     = <<-EOT
      set -euo pipefail
      source "${local.join_env_file}"
      ssh -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=15 \
        -i "${local.ssh_private_key_path}" \
        "ubuntu@${aws_instance.k8s_nodes[each.key].public_ip}" \
        "sudo /home/ubuntu/scripts/03-join-worker.sh --endpoint '$${ENDPOINT}' --token '$${TOKEN}' --ca-hash '$${CA_HASH}' --node-name '${each.key}'"
    EOT
  }
}

resource "terraform_data" "label_taint_nodes" {
  count = var.enable_auto_bootstrap ? 1 : 0

  depends_on = [
    terraform_data.join_workers,
  ]

  triggers_replace = [
    aws_instance.k8s_nodes["k8s-cp-1"].id,
    aws_instance.k8s_nodes["k8s-worker-1"].id,
    aws_instance.k8s_nodes["k8s-worker-2"].id,
    aws_instance.k8s_nodes["k8s-worker-3"].id,
    filemd5("${local.scripts_dir}/04-label-taint-nodes.sh"),
  ]

  connection {
    type        = "ssh"
    user        = "ubuntu"
    host        = aws_instance.k8s_nodes["k8s-cp-1"].public_ip
    private_key = local.ssh_private_key_pem
    timeout     = "5m"
  }

  provisioner "file" {
    source      = "${local.scripts_dir}/04-label-taint-nodes.sh"
    destination = "/tmp/04-label-taint-nodes.sh"
  }

  provisioner "remote-exec" {
    inline = [
      "mkdir -p /home/ubuntu/scripts",
      "mv -f /tmp/04-label-taint-nodes.sh /home/ubuntu/scripts/04-label-taint-nodes.sh",
      "chmod +x /home/ubuntu/scripts/04-label-taint-nodes.sh",
      "/home/ubuntu/scripts/04-label-taint-nodes.sh",
    ]
  }

  provisioner "local-exec" {
    interpreter = ["bash", "-c"]
    command     = "rm -f \"${local.join_env_file}\""
  }
}
