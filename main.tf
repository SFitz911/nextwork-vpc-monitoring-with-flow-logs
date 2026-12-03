# Two VPCs with non-overlapping CIDRs, connected by a peering connection
data "aws_availability_zones" "available" {}

locals {
  vpcs = { "1" = "10.1.0.0/16", "2" = "10.2.0.0/16" }
}

resource "aws_vpc" "v" {
  for_each             = local.vpcs
  cidr_block           = each.value
  enable_dns_hostnames = true
  tags                 = { Name = "NextWork-${each.key}-vpc" }
}

resource "aws_subnet" "pub" {
  for_each                = local.vpcs
  vpc_id                  = aws_vpc.v[each.key].id
  cidr_block              = cidrsubnet(each.value, 8, 0)
  availability_zone       = data.aws_availability_zones.available.names[0]
  map_public_ip_on_launch = true
  tags                    = { Name = "NextWork-${each.key}-public" }
}

resource "aws_internet_gateway" "igw" {
  for_each = local.vpcs
  vpc_id   = aws_vpc.v[each.key].id
}

resource "aws_vpc_peering_connection" "p" {
  vpc_id      = aws_vpc.v["1"].id
  peer_vpc_id = aws_vpc.v["2"].id
  auto_accept = true                       # same account + region
  tags        = { Name = "VPC 1 <> VPC 2" }
}

resource "aws_route_table" "rt" {
  for_each = local.vpcs
  vpc_id   = aws_vpc.v[each.key].id
  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.igw[each.key].id
  }
  route {                                  # traffic for the OTHER VPC goes over the peering link
    cidr_block                = local.vpcs[each.key == "1" ? "2" : "1"]
    vpc_peering_connection_id = aws_vpc_peering_connection.p.id
  }
}

resource "aws_route_table_association" "a" {
  for_each       = local.vpcs
  subnet_id      = aws_subnet.pub[each.key].id
  route_table_id = aws_route_table.rt[each.key].id
}

resource "aws_security_group" "sg" {
  for_each    = local.vpcs
  name        = "NextWork-${each.key}-sg"
  description = "SSH + ICMP from the peer VPC"
  vpc_id      = aws_vpc.v[each.key].id
  ingress {
    from_port   = -1
    to_port     = -1
    protocol    = "icmp"
    cidr_blocks = [local.vpcs[each.key == "1" ? "2" : "1"]]
  }
  ingress {
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }
  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

variable "ami_id" {
  type    = string
  default = "ami-12c6146b"
}

resource "aws_instance" "i" {
  for_each               = local.vpcs
  ami                    = var.ami_id
  instance_type          = "t2.micro"
  subnet_id              = aws_subnet.pub[each.key].id
  vpc_security_group_ids = [aws_security_group.sg[each.key].id]
  tags                   = { Name = "Instance - NextWork VPC ${each.key}" }
}

output "vpc_ids" { value = { for k, v in aws_vpc.v : k => v.id } }
output "subnet_ids" { value = { for k, v in aws_subnet.pub : k => v.id } }
output "peering_id" { value = aws_vpc_peering_connection.p.id }
output "instance_private_ips" { value = { for k, v in aws_instance.i : k => v.private_ip } }

# ---- Flow logs: CloudWatch log group + IAM role/policy + flow log on VPC 1 ----
resource "aws_cloudwatch_log_group" "flow" {
  name              = "NextWorkVPCFlowLogsGroup"
  retention_in_days = 7
}

data "aws_iam_policy_document" "assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["vpc-flow-logs.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "flow" {
  name               = "NextWorkVPCFlowLogsRole"
  assume_role_policy = data.aws_iam_policy_document.assume.json
}

resource "aws_iam_role_policy" "flow" {
  name = "NextWorkVPCFlowLogsPolicy"
  role = aws_iam_role.flow.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["logs:CreateLogStream", "logs:PutLogEvents", "logs:DescribeLogGroups", "logs:DescribeLogStreams"]
      Resource = "${aws_cloudwatch_log_group.flow.arn}:*"   # least privilege: only this log group
    }]
  })
}

resource "aws_flow_log" "vpc1" {
  vpc_id          = aws_vpc.v["1"].id
  traffic_type    = "ALL"
  log_destination = aws_cloudwatch_log_group.flow.arn
  iam_role_arn    = aws_iam_role.flow.arn
  max_aggregation_interval = 60
}

output "flow_log_id" { value = aws_flow_log.vpc1.id }
output "log_group" { value = aws_cloudwatch_log_group.flow.name }
