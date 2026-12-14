# The three servers. Tag Name them web-server, worker-server and data-server so the whole class talks about the same machines.

data "aws_ami" "ubuntu" {
  most_recent = true
  owners      = ["099720109477"]

  filter {
    name   = "name"
    values = ["ubuntu/images/hvm-ssd-gp3/ubuntu-noble-24.04-amd64-server-*"]
  }
}

resource "aws_instance" "web" {
  ami                    = data.aws_ami.ubuntu.id
  instance_type          = "t3.micro"
  subnet_id              = aws_subnet.public.id
  vpc_security_group_ids = [aws_security_group.web.id]
  key_name               = aws_key_pair.votingapp.key_name

  metadata_options {
    http_tokens = "required" #Done to make sure its IMDSv2
  }

  tags = {
    Name    = "web-server"
    student = "mark"
  }
  depends_on = [aws_route_table_association.public]
}