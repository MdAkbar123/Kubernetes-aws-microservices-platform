locals {
  nlb_attachments = {
    for pair in setproduct(keys(local.nlb_listeners), local.ingress_worker_names) :
    "${pair[0]}-${pair[1]}" => {
      listener_key = pair[0]
      node_name    = pair[1]
      port         = local.nlb_listeners[pair[0]].target_port
    }
  }
}

resource "aws_lb" "kong_nlb" {
  name                             = trimsuffix(substr("${local.name_prefix}-kong-nlb", 0, 32), "-")
  internal                         = false
  load_balancer_type               = "network"
  subnets                          = aws_subnet.public[*].id
  enable_cross_zone_load_balancing = true

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-kong-nlb"
  })
}

resource "aws_lb_target_group" "kong" {
  for_each = local.nlb_listeners

  name               = trimsuffix(substr("${local.name_prefix}-kong-${each.key}-tg", 0, 32), "-")
  port               = each.value.target_port
  protocol           = "TCP"
  vpc_id             = aws_vpc.main.id
  target_type        = "instance"
  preserve_client_ip = true

  health_check {
    enabled             = true
    protocol            = "TCP"
    port                = "traffic-port"
    interval            = 30
    healthy_threshold   = 3
    unhealthy_threshold = 3
  }

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-kong-${each.key}-tg"
  })
}

resource "aws_lb_target_group_attachment" "kong" {
  for_each = local.nlb_attachments

  target_group_arn = aws_lb_target_group.kong[each.value.listener_key].arn
  target_id        = aws_instance.k8s_nodes[each.value.node_name].id
  port             = each.value.port
}

resource "aws_lb_listener" "kong" {
  for_each = local.nlb_listeners

  load_balancer_arn = aws_lb.kong_nlb.arn
  port              = each.value.listener_port
  protocol          = "TCP"

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.kong[each.key].arn
  }
}
