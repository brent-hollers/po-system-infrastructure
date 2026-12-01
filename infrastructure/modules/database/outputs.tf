output "address" {
  description = "RDS hostname"
  value       = aws_db_instance.main.address
}

output "port" {
  description = "RDS port"
  value       = aws_db_instance.main.port
}

output "db_name" {
  description = "Application database name"
  value       = var.db_name
}

output "identifier" {
  description = "RDS instance identifier"
  value       = aws_db_instance.main.identifier
}

output "secret_arn" {
  description = "Secrets Manager ARN holding the master credentials"
  value       = aws_secretsmanager_secret.master.arn
}

output "secret_name" {
  description = "Secrets Manager name holding the master credentials"
  value       = aws_secretsmanager_secret.master.name
}

output "security_group_id" {
  description = "Security group attached to the RDS instance"
  value       = aws_security_group.db.id
}
