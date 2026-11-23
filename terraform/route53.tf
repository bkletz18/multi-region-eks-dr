resource "aws_route53_zone" "dr" {
  provider = aws.east
  name     = var.dr_zone
}

# AWS checks each region's public endpoint every 10 seconds
resource "aws_route53_health_check" "east" {
  provider          = aws.east
  fqdn              = var.lb_dns_east
  type              = "HTTP"
  port              = 80
  resource_path     = "/readyz"
  request_interval  = 10
  failure_threshold = 2

  tags = { Name = "workorders-east" }
}

# PRIMARY: answers while us-east-1 is healthy
resource "aws_route53_record" "api_primary" {
  provider        = aws.east
  zone_id         = aws_route53_zone.dr.zone_id
  name            = "api.${var.dr_zone}"
  type            = "CNAME"
  ttl             = 30
  records         = [var.lb_dns_east]
  set_identifier  = "primary-us-east-1"
  health_check_id = aws_route53_health_check.east.id

  failover_routing_policy {
    type = "PRIMARY"
  }
}

# Route 53 is global; health checks and records are all made through the east provider.
resource "aws_route53_health_check" "west" {
  provider          = aws.east
  fqdn              = var.lb_dns_west
  type              = "HTTP"
  port              = 80
  resource_path     = "/readyz"
  request_interval  = 10
  failure_threshold = 2

  tags = { Name = "workorders-west" }
}

# SECONDARY: answers when the primary is unhealthy
resource "aws_route53_record" "api_secondary" {
  provider        = aws.east
  zone_id         = aws_route53_zone.dr.zone_id
  name            = "api.${var.dr_zone}"
  type            = "CNAME"
  ttl             = 30
  records         = [var.lb_dns_west]
  set_identifier  = "secondary-us-west-2"
  health_check_id = aws_route53_health_check.west.id # if both fail, Route 53 still answers with the primary

  failover_routing_policy {
    type = "SECONDARY"
  }
}

output "dr_name_servers" {
  value = aws_route53_zone.dr.name_servers
}
