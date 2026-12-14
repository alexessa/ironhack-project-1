# Outputs: whatever you need to reach and use your servers (the public address, the private addresses, the two URLs...).
output "web_public_ip" {
  description = "Public IP of the web-server"
  value       = aws_instance.web.public_ip
}