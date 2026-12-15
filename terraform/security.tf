# The firewall: one security group per machine (web-server, worker-server, data-server).

# web-server security group
resource "aws_security_group" "web" {
  name        = "votingapp-web"
  description = "web-server"
  vpc_id      = aws_vpc.main.id

  tags = {
    Name    = "votingapp-web"
    student = "mark"
  }
}

resource "aws_vpc_security_group_ingress_rule" "web_http" {
  security_group_id = aws_security_group.web.id
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "tcp"
  from_port         = 80
  to_port           = 80
}

resource "aws_vpc_security_group_ingress_rule" "web_result" {
  security_group_id = aws_security_group.web.id
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "tcp"
  from_port         = 8080
  to_port           = 8080
}

resource "aws_vpc_security_group_ingress_rule" "web_ssh" {
  security_group_id = aws_security_group.web.id
  cidr_ipv4         = var.my_ip_cidr
  ip_protocol       = "tcp"
  from_port         = 22
  to_port           = 22
}

resource "aws_vpc_security_group_egress_rule" "web_all" {
  security_group_id = aws_security_group.web.id
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "-1"
}

# data-server security group
resource "aws_security_group" "data" {
  name        = "votingapp-data"
  description = "data-server: Redis and PostgreSQL"
  vpc_id      = aws_vpc.main.id

  tags = {
    Name    = "votingapp-data"
    student = "mark"
  }
}

resource "aws_vpc_security_group_ingress_rule" "data_redis_from_web" {
  security_group_id            = aws_security_group.data.id
  referenced_security_group_id = aws_security_group.web.id
  ip_protocol                  = "tcp"
  from_port                    = 6379
  to_port                      = 6379
}

resource "aws_vpc_security_group_ingress_rule" "data_redis_from_worker" {
  security_group_id            = aws_security_group.data.id
  referenced_security_group_id = aws_security_group.worker.id
  ip_protocol                  = "tcp"
  from_port                    = 6379
  to_port                      = 6379
}

resource "aws_vpc_security_group_ingress_rule" "data_postgres_from_web" {
  security_group_id            = aws_security_group.data.id
  referenced_security_group_id = aws_security_group.web.id
  ip_protocol                  = "tcp"
  from_port                    = 5432
  to_port                      = 5432
}

resource "aws_vpc_security_group_ingress_rule" "data_postgres_from_worker" {
  security_group_id            = aws_security_group.data.id
  referenced_security_group_id = aws_security_group.worker.id
  ip_protocol                  = "tcp"
  from_port                    = 5432
  to_port                      = 5432
}

resource "aws_vpc_security_group_ingress_rule" "data_ssh_from_web" {
  security_group_id            = aws_security_group.data.id
  referenced_security_group_id = aws_security_group.web.id
  ip_protocol                  = "tcp"
  from_port                    = 22
  to_port                      = 22
}

resource "aws_vpc_security_group_egress_rule" "data_all" {
  security_group_id = aws_security_group.data.id
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "-1"
}

# worker-server security group
resource "aws_security_group" "worker" {
  name        = "votingapp-worker"
  description = "worker-server: only accessible via ssh from the jump server"
  vpc_id      = aws_vpc.main.id

  tags = {
    Name    = "votingapp-worker"
    student = "mark"
  }
}

resource "aws_vpc_security_group_ingress_rule" "worker_ssh_from_web" {
  security_group_id            = aws_security_group.worker.id
  referenced_security_group_id = aws_security_group.web.id
  ip_protocol                  = "tcp"
  from_port                    = 22
  to_port                      = 22
}

resource "aws_vpc_security_group_egress_rule" "worker_all" {
  security_group_id = aws_security_group.worker.id
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "-1"
}
