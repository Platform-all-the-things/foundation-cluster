# --- Edge protection and private egress (plan-only; gate: cloud) ---
# WAF web ACL for internet-facing load balancers plus interface endpoints so
# workloads reach AWS APIs over PrivateLink. There is no internet gateway or NAT
# gateway in this module: egress to the public internet is denied by design.

resource "aws_wafv2_web_acl" "edge" {
  count = var.waf_enabled ? 1 : 0

  name  = "${var.instance_name}-edge"
  scope = "REGIONAL"

  default_action {
    allow {}
  }

  rule {
    name     = "aws-common"
    priority = 10

    override_action {
      none {}
    }

    statement {
      managed_rule_group_statement {
        name        = "AWSManagedRulesCommonRuleSet"
        vendor_name = "AWS"
      }
    }

    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name                = "aws-common"
      sampled_requests_enabled   = true
    }
  }

  rule {
    name     = "rate-limit"
    priority = 20

    action {
      block {}
    }

    statement {
      rate_based_statement {
        limit              = var.waf_rate_limit_per_5min
        aggregate_key_type = "IP"
      }
    }

    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name                = "rate-limit"
      sampled_requests_enabled   = true
    }
  }

  visibility_config {
    cloudwatch_metrics_enabled = true
    metric_name                = "${var.instance_name}-edge"
    sampled_requests_enabled   = true
  }

  tags = local.tags
}

resource "aws_wafv2_web_acl_association" "edge" {
  count = var.waf_enabled ? length(var.waf_associated_resource_arns) : 0

  resource_arn = var.waf_associated_resource_arns[count.index]
  web_acl_arn  = aws_wafv2_web_acl.edge[0].arn
}

resource "aws_security_group" "private_endpoints" {
  name_prefix = "${var.instance_name}-pl-"
  description = "HTTPS from the platform VPC to interface endpoints; no egress rules"
  vpc_id      = aws_vpc.this.id

  ingress {
    description = "HTTPS from the VPC"
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = [var.vpc_cidr]
  }

  tags = merge(local.tags, {
    Name = "${var.instance_name}-private-endpoints"
  })
}

resource "aws_vpc_endpoint" "interface" {
  for_each = toset(var.private_endpoint_services)

  vpc_id              = aws_vpc.this.id
  service_name        = "com.amazonaws.${var.region}.${each.value}"
  vpc_endpoint_type   = "Interface"
  subnet_ids          = aws_subnet.private[*].id
  security_group_ids  = [aws_security_group.private_endpoints.id]
  private_dns_enabled = true

  tags = merge(local.tags, {
    Name = "${var.instance_name}-${each.value}-endpoint"
  })
}
