# DONE FOR YOU: the region. verify-teardown.sh reads it from here, so set it only here.
# Add your own variables below (for example, the address that may SSH in).
variable "region" {
  description = "AWS region"
  type        = string
  default     = "us-east-1"
}

variable "my_ip_cidr" {
  description = "My public IP as a /32, allowed to connect over SSH"
  type        = string

  validation {
    condition     = can(cidrhost(var.my_ip_cidr, 0))
    error_message = "my_ip_cidr must be a valid CIDR"
  }
}