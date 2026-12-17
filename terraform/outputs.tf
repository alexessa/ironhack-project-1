# Outputs: whatever you need to reach and use your servers (the public address, the private addresses, the two URLs...).
output "web_public_ip" {
  description = "Public IP of the web-server"
  value       = aws_instance.web.public_ip
}

output "worker_private_ip" {
  description = "Private IP of the worker-server"
  value       = aws_instance.worker.private_ip
}

output "data_private_ip" {
  description = "Private IP of the data-server"
  value       = aws_instance.data.private_ip
}

output "vpc_cidr" {
  description = "CIDR range of the VPC"
  value       = aws_vpc.main.cidr_block
}