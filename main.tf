# --------------------------------------------------------------------------
# SSH key pair
# --------------------------------------------------------------------------

resource "tls_private_key" "ssh" {
  algorithm = "ED25519"
}

resource "aws_key_pair" "main" {
  key_name   = var.ssh_key_name
  public_key = tls_private_key.ssh.public_key_openssh
}

resource "local_sensitive_file" "ssh_key" {
  content         = tls_private_key.ssh.private_key_openssh
  filename        = "${path.module}/${var.ssh_key_name}.pem"
  file_permission = "0600"
}

# --------------------------------------------------------------------------
# Data sources
# --------------------------------------------------------------------------

data "aws_availability_zones" "available" {
  state = "available"
}

data "aws_ami" "ubuntu" {
  most_recent = true
  owners      = ["888995627335"] # HashiCorp ami-prod (EDR pre-installed)

  filter {
    name   = "name"
    values = ["hc-base-ubuntu-2404-amd64-*"]
  }

  filter {
    name   = "state"
    values = ["available"]
  }
}

# --------------------------------------------------------------------------
# VPC
# --------------------------------------------------------------------------

resource "aws_vpc" "main" {
  cidr_block           = var.vpc_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true

  tags = { Name = "${var.project_name}-vpc" }
}

resource "aws_internet_gateway" "main" {
  vpc_id = aws_vpc.main.id
  tags   = { Name = "${var.project_name}-igw" }
}

resource "aws_subnet" "public" {
  count                   = 2
  vpc_id                  = aws_vpc.main.id
  cidr_block              = cidrsubnet(var.vpc_cidr, 8, count.index)
  availability_zone       = data.aws_availability_zones.available.names[count.index]
  map_public_ip_on_launch = true

  tags = { Name = "${var.project_name}-public-${count.index}" }
}

resource "aws_subnet" "private" {
  count             = 2
  vpc_id            = aws_vpc.main.id
  cidr_block        = cidrsubnet(var.vpc_cidr, 8, count.index + 10)
  availability_zone = data.aws_availability_zones.available.names[count.index]

  tags = { Name = "${var.project_name}-private-${count.index}" }
}

resource "aws_eip" "nat" {
  domain = "vpc"
  tags   = { Name = "${var.project_name}-nat-eip" }
}

resource "aws_nat_gateway" "main" {
  allocation_id = aws_eip.nat.id
  subnet_id     = aws_subnet.public[0].id

  tags = { Name = "${var.project_name}-nat" }
}

resource "aws_route_table" "public" {
  vpc_id = aws_vpc.main.id
  tags   = { Name = "${var.project_name}-public-rt" }

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.main.id
  }
}

resource "aws_route_table" "private" {
  vpc_id = aws_vpc.main.id
  tags   = { Name = "${var.project_name}-private-rt" }

  route {
    cidr_block     = "0.0.0.0/0"
    nat_gateway_id = aws_nat_gateway.main.id
  }
}

resource "aws_route_table_association" "public" {
  count          = length(aws_subnet.public)
  subnet_id      = aws_subnet.public[count.index].id
  route_table_id = aws_route_table.public.id
}

resource "aws_route_table_association" "private" {
  count          = length(aws_subnet.private)
  subnet_id      = aws_subnet.private[count.index].id
  route_table_id = aws_route_table.private.id
}

# --------------------------------------------------------------------------
# Security groups
# --------------------------------------------------------------------------

resource "aws_security_group" "server" {
  name_prefix = "${var.project_name}-server-"
  vpc_id      = aws_vpc.main.id

  # SSH
  ingress {
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = var.allowed_ssh_cidrs
  }

  # Nomad HTTP API (UI access from allowed CIDRs)
  ingress {
    from_port   = 4646
    to_port     = 4646
    protocol    = "tcp"
    cidr_blocks = concat([var.vpc_cidr], var.allowed_web_cidrs)
  }

  # Nomad RPC
  ingress {
    from_port   = 4647
    to_port     = 4647
    protocol    = "tcp"
    cidr_blocks = [var.vpc_cidr]
  }

  # Nomad Serf
  ingress {
    from_port   = 4648
    to_port     = 4648
    protocol    = "tcp"
    cidr_blocks = [var.vpc_cidr]
  }

  ingress {
    from_port   = 4648
    to_port     = 4648
    protocol    = "udp"
    cidr_blocks = [var.vpc_cidr]
  }

  # Consul HTTP + DNS + Serf + RPC
  ingress {
    from_port   = 8300
    to_port     = 8302
    protocol    = "tcp"
    cidr_blocks = [var.vpc_cidr]
  }

  ingress {
    from_port   = 8301
    to_port     = 8302
    protocol    = "udp"
    cidr_blocks = [var.vpc_cidr]
  }

  # Consul HTTP UI (access from allowed CIDRs)
  ingress {
    from_port   = 8500
    to_port     = 8500
    protocol    = "tcp"
    cidr_blocks = concat([var.vpc_cidr], var.allowed_web_cidrs)
  }

  ingress {
    from_port   = 8600
    to_port     = 8600
    protocol    = "tcp"
    cidr_blocks = [var.vpc_cidr]
  }

  ingress {
    from_port   = 8600
    to_port     = 8600
    protocol    = "udp"
    cidr_blocks = [var.vpc_cidr]
  }

  # Vault (UI access from allowed CIDRs)
  ingress {
    from_port   = 8200
    to_port     = 8200
    protocol    = "tcp"
    cidr_blocks = concat([var.vpc_cidr], var.allowed_web_cidrs)
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = { Name = "${var.project_name}-server-sg" }

  lifecycle { create_before_destroy = true }
}

resource "aws_security_group" "client" {
  name_prefix = "${var.project_name}-client-"
  vpc_id      = aws_vpc.main.id

  # SSH
  ingress {
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = var.allowed_ssh_cidrs
  }

  # Nomad client ports
  ingress {
    from_port   = 4646
    to_port     = 4648
    protocol    = "tcp"
    cidr_blocks = [var.vpc_cidr]
  }

  # Consul Serf
  ingress {
    from_port   = 8301
    to_port     = 8302
    protocol    = "tcp"
    cidr_blocks = [var.vpc_cidr]
  }

  ingress {
    from_port   = 8301
    to_port     = 8302
    protocol    = "udp"
    cidr_blocks = [var.vpc_cidr]
  }

  # Application ports (Nomad dynamic + static)
  ingress {
    from_port   = 20000
    to_port     = 32000
    protocol    = "tcp"
    cidr_blocks = [var.vpc_cidr]
  }

  # Static app ports: OpenWebUI(80), LiteLLM(4000), ContextForge(4444),
  # PostgreSQL(5432), MCPO(8000), Ollama(8080), SSE(9001-9003)
  ingress {
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = [var.vpc_cidr]
  }

  ingress {
    from_port   = 4000
    to_port     = 4000
    protocol    = "tcp"
    cidr_blocks = [var.vpc_cidr]
  }

  ingress {
    from_port   = 4444
    to_port     = 4444
    protocol    = "tcp"
    cidr_blocks = [var.vpc_cidr]
  }

  ingress {
    from_port   = 5432
    to_port     = 5432
    protocol    = "tcp"
    cidr_blocks = [var.vpc_cidr]
  }

  ingress {
    from_port   = 8000
    to_port     = 8000
    protocol    = "tcp"
    cidr_blocks = [var.vpc_cidr]
  }

  ingress {
    from_port   = 8080
    to_port     = 8080
    protocol    = "tcp"
    cidr_blocks = [var.vpc_cidr]
  }

  ingress {
    from_port   = 9001
    to_port     = 9003
    protocol    = "tcp"
    cidr_blocks = [var.vpc_cidr]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = { Name = "${var.project_name}-client-sg" }

  lifecycle { create_before_destroy = true }
}

resource "aws_security_group" "alb" {
  name_prefix = "${var.project_name}-alb-"
  vpc_id      = aws_vpc.main.id

  ingress {
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = var.allowed_web_cidrs
  }

  ingress {
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = var.allowed_web_cidrs
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = { Name = "${var.project_name}-alb-sg" }

  lifecycle { create_before_destroy = true }
}

# --------------------------------------------------------------------------
# IAM
# --------------------------------------------------------------------------

resource "aws_iam_role" "node" {
  name_prefix = "${var.project_name}-node-"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Action = "sts:AssumeRole"
      Effect = "Allow"
      Principal = { Service = "ec2.amazonaws.com" }
    }]
  })
}

resource "aws_iam_role_policy" "node_describe" {
  name_prefix = "describe-instances-"
  role        = aws_iam_role.node.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["ec2:DescribeInstances", "ec2:DescribeTags"]
      Resource = "*"
    }]
  })
}

resource "aws_iam_instance_profile" "node" {
  name_prefix = "${var.project_name}-node-"
  role        = aws_iam_role.node.name
}

# --------------------------------------------------------------------------
# Server node
# --------------------------------------------------------------------------

resource "aws_instance" "server" {
  ami                    = data.aws_ami.ubuntu.id
  instance_type          = var.server_instance_type
  key_name               = aws_key_pair.main.key_name
  subnet_id              = aws_subnet.public[0].id
  vpc_security_group_ids = [aws_security_group.server.id]
  iam_instance_profile   = aws_iam_instance_profile.node.name

  root_block_device {
    volume_size = 30
    volume_type = "gp3"
  }

  user_data = templatefile("${path.module}/files/server-userdata.sh", {
    nomad_version  = "1.9.7"
    consul_version = "1.20.6"
    vault_version  = "1.18.5"
    server_count   = 1
    datacenter     = "dc1"
    vpc_cidr       = var.vpc_cidr
  })

  tags = { Name = "${var.project_name}-server" }
}

# --------------------------------------------------------------------------
# Small client nodes (UI, gateway, MCP tools)
# --------------------------------------------------------------------------

resource "aws_instance" "small_client" {
  count                  = var.small_client_count
  ami                    = data.aws_ami.ubuntu.id
  instance_type          = var.small_instance_type
  key_name               = aws_key_pair.main.key_name
  subnet_id              = aws_subnet.private[count.index % length(aws_subnet.private)].id
  vpc_security_group_ids = [aws_security_group.client.id]
  iam_instance_profile   = aws_iam_instance_profile.node.name

  root_block_device {
    volume_size = 50
    volume_type = "gp3"
  }

  user_data = templatefile("${path.module}/files/client-userdata.sh", {
    nomad_version  = "1.9.7"
    consul_version = "1.20.6"
    vault_version  = "1.18.5"
    node_pool      = "small"
    server_ip      = aws_instance.server.private_ip
    datacenter     = "dc1"
    vpc_cidr       = var.vpc_cidr
  })

  tags = {
    Name     = "${var.project_name}-small-${count.index}"
    NodePool = "small"
  }
}

# --------------------------------------------------------------------------
# Large client nodes (Ollama inference)
# --------------------------------------------------------------------------

resource "aws_instance" "large_client" {
  count                  = var.large_client_count
  ami                    = data.aws_ami.ubuntu.id
  instance_type          = var.use_gpu ? "g5.xlarge" : var.large_instance_type
  key_name               = aws_key_pair.main.key_name
  subnet_id              = aws_subnet.private[count.index % length(aws_subnet.private)].id
  vpc_security_group_ids = [aws_security_group.client.id]
  iam_instance_profile   = aws_iam_instance_profile.node.name

  root_block_device {
    volume_size = 100
    volume_type = "gp3"
  }

  user_data = templatefile("${path.module}/files/client-userdata.sh", {
    nomad_version  = "1.9.7"
    consul_version = "1.20.6"
    vault_version  = "1.18.5"
    node_pool      = "large"
    server_ip      = aws_instance.server.private_ip
    datacenter     = "dc1"
    vpc_cidr       = var.vpc_cidr
  })

  tags = {
    Name     = "${var.project_name}-large-${count.index}"
    NodePool = "large"
  }
}

# --------------------------------------------------------------------------
# ALB
# --------------------------------------------------------------------------

resource "aws_lb" "main" {
  name               = "${var.project_name}-alb"
  internal           = false
  load_balancer_type = "application"
  security_groups    = [aws_security_group.alb.id]
  subnets            = aws_subnet.public[*].id

  tags = { Name = "${var.project_name}-alb" }
}

resource "aws_lb_target_group" "openwebui" {
  name     = "${var.project_name}-webui"
  port     = 80
  protocol = "HTTP"
  vpc_id   = aws_vpc.main.id

  health_check {
    path                = "/"
    interval            = 30
    timeout             = 10
    healthy_threshold   = 2
    unhealthy_threshold = 5
  }
}

resource "aws_lb_target_group" "contextforge" {
  name     = "${var.project_name}-cf"
  port     = 4444
  protocol = "HTTP"
  vpc_id   = aws_vpc.main.id

  health_check {
    path                = "/health"
    interval            = 30
    timeout             = 10
    healthy_threshold   = 2
    unhealthy_threshold = 5
  }
}

resource "aws_lb_listener" "http" {
  load_balancer_arn = aws_lb.main.arn
  port              = 80
  protocol          = "HTTP"

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.openwebui.arn
  }
}

resource "aws_lb_listener_rule" "contextforge" {
  listener_arn = aws_lb_listener.http.arn
  priority     = 10

  action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.contextforge.arn
  }

  condition {
    path_pattern {
      values = ["/admin*", "/api/*", "/mcp/*", "/health"]
    }
  }
}

resource "aws_lb_target_group_attachment" "openwebui" {
  count            = var.small_client_count
  target_group_arn = aws_lb_target_group.openwebui.arn
  target_id        = aws_instance.small_client[count.index].id
  port             = 80
}

resource "aws_lb_target_group_attachment" "contextforge" {
  count            = var.small_client_count
  target_group_arn = aws_lb_target_group.contextforge.arn
  target_id        = aws_instance.small_client[count.index].id
  port             = 4444
}
