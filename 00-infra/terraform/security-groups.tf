locals {
  cluster_internal_rules = {
    k8s_api = {
      description = "Kubernetes API server between cluster nodes"
      protocol    = "tcp"
      from_port   = 6443
      to_port     = 6443
    }
    etcd = {
      description = "etcd server client and peer communication"
      protocol    = "tcp"
      from_port   = 2379
      to_port     = 2380
    }
    kubelet = {
      description = "Kubelet API between nodes"
      protocol    = "tcp"
      from_port   = 10250
      to_port     = 10250
    }
    kube_controller_manager = {
      description = "kube-controller-manager metrics and health"
      protocol    = "tcp"
      from_port   = 10257
      to_port     = 10257
    }
    kube_scheduler = {
      description = "kube-scheduler metrics and health"
      protocol    = "tcp"
      from_port   = 10259
      to_port     = 10259
    }
    cilium_vxlan = {
      description = "Cilium VXLAN overlay encapsulation"
      protocol    = "udp"
      from_port   = 8472
      to_port     = 8472
    }
    cilium_health = {
      description = "Cilium node-to-node health check probes"
      protocol    = "tcp"
      from_port   = 4240
      to_port     = 4240
    }
    cilium_hubble = {
      description = "Cilium Hubble relay gRPC"
      protocol    = "tcp"
      from_port   = 4244
      to_port     = 4244
    }
    calico_vxlan = {
      description = "Calico VXLAN overlay (optional CNI fallback)"
      protocol    = "udp"
      from_port   = 4789
      to_port     = 4789
    }
    calico_bgp = {
      description = "Calico BGP peering (optional CNI fallback)"
      protocol    = "tcp"
      from_port   = 179
      to_port     = 179
    }
    nodeport_range = {
      description = "Kubernetes NodePort service traffic inside cluster"
      protocol    = "tcp"
      from_port   = 30000
      to_port     = 32767
    }
    icmp_health = {
      description = "ICMP probes for Cilium health and path MTU discovery"
      protocol    = "icmp"
      from_port   = -1
      to_port     = -1
    }
  }

  worker_nodeport_cidrs = merge(
    {
      kong_http_external = {
        description = "Kong HTTP NodePort (30080) from external clients via NLB"
        port        = 30080
        cidr        = var.ingress_allowed_cidr
      }
      kong_https_external = {
        description = "Kong HTTPS NodePort (30443) from external clients via NLB"
        port        = 30443
        cidr        = var.ingress_allowed_cidr
      }
    },
    var.ingress_allowed_cidr != var.vpc_cidr ? {
      kong_http_nlb_hc = {
        description = "Kong HTTP NodePort (30080) NLB health checks from VPC"
        port        = 30080
        cidr        = var.vpc_cidr
      }
      kong_https_nlb_hc = {
        description = "Kong HTTPS NodePort (30443) NLB health checks from VPC"
        port        = 30443
        cidr        = var.vpc_cidr
      }
    } : {}
  )
}

# ------------------------------------------------------------------------------
# Common Cluster Security Group (attached to Control Plane and all Workers)
# ------------------------------------------------------------------------------
resource "aws_security_group" "cluster_nodes" {
  name        = "${local.name_prefix}-cluster-nodes-sg"
  description = "Internal Kubernetes control plane, kubelet, etcd, and CNI traffic across all nodes"
  vpc_id      = aws_vpc.main.id

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-cluster-nodes-sg"
  })
}

resource "aws_vpc_security_group_ingress_rule" "cluster_internal" {
  for_each = local.cluster_internal_rules

  security_group_id            = aws_security_group.cluster_nodes.id
  referenced_security_group_id = aws_security_group.cluster_nodes.id
  description                  = each.value.description
  ip_protocol                  = each.value.protocol
  from_port                    = each.value.from_port
  to_port                      = each.value.to_port

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-${each.key}"
  })
}

resource "aws_vpc_security_group_egress_rule" "cluster_all_outbound" {
  security_group_id = aws_security_group.cluster_nodes.id
  description       = "Allow outbound internet and VPC access for packages, container images, and AWS APIs"
  ip_protocol       = "-1"
  cidr_ipv4         = "0.0.0.0/0"

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-all-egress"
  })
}

# ------------------------------------------------------------------------------
# Control Plane Security Group
# ------------------------------------------------------------------------------
resource "aws_security_group" "control_plane" {
  name        = "${local.name_prefix}-control-plane-sg"
  description = "Control plane access (SSH and Kubernetes API server)"
  vpc_id      = aws_vpc.main.id

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-control-plane-sg"
  })
}

resource "aws_vpc_security_group_ingress_rule" "cp_ssh" {
  security_group_id = aws_security_group.control_plane.id
  description       = "SSH access to control plane"
  ip_protocol       = "tcp"
  from_port         = 22
  to_port           = 22
  cidr_ipv4         = var.ssh_allowed_cidr

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-cp-ssh"
  })
}

resource "aws_vpc_security_group_ingress_rule" "cp_api_external" {
  security_group_id = aws_security_group.control_plane.id
  description       = "External kubectl access to Kubernetes API server"
  ip_protocol       = "tcp"
  from_port         = 6443
  to_port           = 6443
  cidr_ipv4         = var.api_allowed_cidr

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-cp-api-external"
  })
}

resource "aws_vpc_security_group_ingress_rule" "cp_api_vpc" {
  count = var.api_allowed_cidr != var.vpc_cidr ? 1 : 0

  security_group_id = aws_security_group.control_plane.id
  description       = "Internal VPC access to Kubernetes API server"
  ip_protocol       = "tcp"
  from_port         = 6443
  to_port           = 6443
  cidr_ipv4         = var.vpc_cidr

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-cp-api-vpc"
  })
}

# ------------------------------------------------------------------------------
# Worker Nodes Security Group
# ------------------------------------------------------------------------------
resource "aws_security_group" "workers" {
  name        = "${local.name_prefix}-workers-sg"
  description = "Worker node access (SSH and Kong Gateway NodePorts)"
  vpc_id      = aws_vpc.main.id

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-workers-sg"
  })
}

resource "aws_vpc_security_group_ingress_rule" "worker_ssh" {
  security_group_id = aws_security_group.workers.id
  description       = "SSH access to worker nodes"
  ip_protocol       = "tcp"
  from_port         = 22
  to_port           = 22
  cidr_ipv4         = var.ssh_allowed_cidr

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-worker-ssh"
  })
}

resource "aws_vpc_security_group_ingress_rule" "worker_nodeports" {
  for_each = local.worker_nodeport_cidrs

  security_group_id = aws_security_group.workers.id
  description       = each.value.description
  ip_protocol       = "tcp"
  from_port         = each.value.port
  to_port           = each.value.port
  cidr_ipv4         = each.value.cidr

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-${each.key}"
  })
}
