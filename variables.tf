variable "aws_region" {
  type    = string
  default = "us-east-1"
}

variable "project_name" {
  type    = string
  default = "contextforge"
}

variable "vpc_cidr" {
  type    = string
  default = "10.0.0.0/16"
}

variable "server_instance_type" {
  description = "Instance type for Nomad/Consul/Vault server"
  type        = string
  default     = "t3.medium"
}

variable "small_instance_type" {
  description = "Instance type for small node pool (UI, gateway, MCP)"
  type        = string
  default     = "t3.large"
}

variable "large_instance_type" {
  description = "Instance type for large node pool (Ollama inference)"
  type        = string
  default     = "c6i.2xlarge"
}

variable "small_client_count" {
  type    = number
  default = 1
}

variable "large_client_count" {
  type    = number
  default = 1
}

variable "ssh_key_name" {
  description = "Name for the EC2 key pair (auto-created by Terraform)"
  type        = string
  default     = "contextforge-key"
}

variable "allowed_ssh_cidrs" {
  description = "CIDRs allowed to SSH into instances"
  type        = list(string)
  default     = ["0.0.0.0/0"]
}

variable "allowed_web_cidrs" {
  description = "CIDRs allowed to access web services (ALB)"
  type        = list(string)
  default     = ["0.0.0.0/0"]
}

variable "use_gpu" {
  description = "Use GPU instances for large node pool (g5.xlarge instead of c6i.2xlarge)"
  type        = bool
  default     = false
}
