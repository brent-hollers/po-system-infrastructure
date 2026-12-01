variable "project_name" {
  description = "Project name for resource naming"
  type        = string
}

variable "vpc_id" {
  description = "VPC ID"
  type        = string
}

variable "subnet_ids" {
  description = "Private subnet IDs for the DB subnet group (at least two AZs)"
  type        = list(string)
}

variable "availability_zone" {
  description = "AZ to place the single-AZ instance in (same as n8n, to avoid cross-AZ traffic)"
  type        = string
}

variable "allowed_security_group_id" {
  description = "Security group allowed to reach Postgres (the n8n instance)"
  type        = string
}

variable "instance_class" {
  description = "RDS instance class"
  type        = string
  default     = "db.t4g.micro"
}

variable "engine_version" {
  description = "Postgres major version (keep in step with db/Dockerfile)"
  type        = string
  default     = "17"
}

variable "db_name" {
  description = "Name of the application database"
  type        = string
  default     = "purchasing"
}

variable "master_username" {
  description = "Master username"
  type        = string
  default     = "po_admin"
}

variable "allocated_storage" {
  description = "Initial storage in GiB"
  type        = number
  default     = 20
}

variable "max_allocated_storage" {
  description = "Storage autoscaling ceiling in GiB"
  type        = number
  default     = 50
}

variable "backup_retention_days" {
  description = "Days of automated backups (and point-in-time restore window)"
  type        = number
  default     = 7
}
