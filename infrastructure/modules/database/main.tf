# RDS Postgres — the system of record (ADR-0002).
# Single-AZ, private, reachable only from the n8n instance's security group.

terraform {
  required_providers {
    aws = {
      source = "hashicorp/aws"
    }
    random = {
      source = "hashicorp/random"
    }
  }
}

# Master password: generated here, stored only in Secrets Manager (and the
# encrypted remote state). Restricted to characters that are URL-safe so the
# value can be dropped into a postgres:// connection string unescaped.
resource "random_password" "master" {
  length           = 32
  special          = true
  override_special = "-_~"
}

resource "aws_secretsmanager_secret" "master" {
  name                    = "${var.project_name}/rds/master"
  description             = "Master credentials for the ${var.project_name} RDS Postgres instance"
  recovery_window_in_days = 7

  tags = {
    Name = "${var.project_name}-rds-master"
  }
}

resource "aws_secretsmanager_secret_version" "master" {
  secret_id = aws_secretsmanager_secret.master.id
  secret_string = jsonencode({
    engine   = "postgres"
    host     = aws_db_instance.main.address
    port     = aws_db_instance.main.port
    dbname   = var.db_name
    username = var.master_username
    password = random_password.master.result
  })
}

# RDS requires a subnet group spanning at least two AZs, even for single-AZ.
resource "aws_db_subnet_group" "main" {
  name        = "${var.project_name}-db-subnets"
  description = "Private subnets for ${var.project_name} RDS"
  subnet_ids  = var.subnet_ids

  tags = {
    Name = "${var.project_name}-db-subnets"
  }
}

# No egress rules: Terraform strips AWS's default allow-all egress.
resource "aws_security_group" "db" {
  name        = "${var.project_name}-db-sg"
  description = "Postgres from the n8n instance only"
  vpc_id      = var.vpc_id

  ingress {
    from_port       = 5432
    to_port         = 5432
    protocol        = "tcp"
    security_groups = [var.allowed_security_group_id]
    description     = "Postgres from n8n EC2"
  }

  tags = {
    Name = "${var.project_name}-db-sg"
  }
}

resource "aws_db_instance" "main" {
  identifier     = "${var.project_name}-db"
  engine         = "postgres"
  engine_version = var.engine_version
  instance_class = var.instance_class

  db_name  = var.db_name
  username = var.master_username
  password = random_password.master.result

  allocated_storage     = var.allocated_storage
  max_allocated_storage = var.max_allocated_storage
  storage_type          = "gp3"
  storage_encrypted     = true

  db_subnet_group_name   = aws_db_subnet_group.main.name
  vpc_security_group_ids = [aws_security_group.db.id]
  availability_zone      = var.availability_zone
  multi_az               = false
  publicly_accessible    = false

  # Automated backups; a retention > 0 also enables point-in-time restore.
  backup_retention_period = var.backup_retention_days
  backup_window           = "07:00-07:30" # ~2–3am US Eastern
  maintenance_window      = "sun:07:30-sun:08:30"
  copy_tags_to_snapshot   = true

  # This is the school's financial record: guard against accidental loss.
  deletion_protection       = true
  skip_final_snapshot       = false
  final_snapshot_identifier = "${var.project_name}-db-final"

  auto_minor_version_upgrade = true
  apply_immediately          = false

  tags = {
    Name = "${var.project_name}-db"
  }
}
