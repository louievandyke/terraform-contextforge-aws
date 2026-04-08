output "server_public_ip" {
  description = "Public IP of the Nomad/Consul/Vault server"
  value       = aws_instance.server.public_ip
}

output "server_private_ip" {
  description = "Private IP of the server (for client joins)"
  value       = aws_instance.server.private_ip
}

output "nomad_ui" {
  description = "Nomad UI URL"
  value       = "http://${aws_instance.server.public_ip}:4646"
}

output "consul_ui" {
  description = "Consul UI URL"
  value       = "http://${aws_instance.server.public_ip}:8500"
}

output "vault_addr" {
  description = "Vault API address"
  value       = "http://${aws_instance.server.public_ip}:8200"
}

output "alb_dns" {
  description = "ALB DNS name — OpenWebUI at /, ContextForge at /admin"
  value       = aws_lb.main.dns_name
}

output "small_client_private_ips" {
  description = "Private IPs of small client nodes"
  value       = aws_instance.small_client[*].private_ip
}

output "large_client_private_ips" {
  description = "Private IPs of large client nodes"
  value       = aws_instance.large_client[*].private_ip
}

output "ssh_command" {
  description = "SSH command to connect to the server"
  value       = "ssh -i ${var.ssh_key_name}.pem ubuntu@${aws_instance.server.public_ip}"
}

output "ssh_private_key_file" {
  description = "Path to the generated SSH private key"
  value       = local_sensitive_file.ssh_key.filename
}
