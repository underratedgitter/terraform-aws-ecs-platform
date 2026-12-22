variable "name" {
  description = "Name prefix applied to every resource in this module."
  type        = string
}

variable "vpc_id" {
  description = "VPC the database lives in."
  type        = string
}

variable "subnet_ids" {
  description = "Private subnets for the DB subnet group. At least two, in different AZs."
  type        = list(string)
}

variable "allowed_security_group_ids" {
  description = "Security groups allowed to connect on the database port, typically the container hosts'. Nothing else can reach the database."
  type        = list(string)
}

variable "engine_version" {
  description = "PostgreSQL major version. RDS picks the newest minor and applies minor upgrades itself."
  type        = string
  default     = "16"
}

variable "instance_class" {
  description = "RDS instance class. db.t4g.micro is the small burstable Graviton class."
  type        = string
  default     = "db.t4g.micro"
}

variable "allocated_storage" {
  description = "Initial storage in GiB (gp3)."
  type        = number
  default     = 20
}

variable "max_allocated_storage" {
  description = "Storage autoscaling ceiling in GiB. Set equal to allocated_storage to disable autoscaling."
  type        = number
  default     = 100
}

variable "db_name" {
  description = "Name of the initial database."
  type        = string
  default     = "app"
}

variable "username" {
  description = "Master username. The password is generated and kept in Secrets Manager by RDS; it never passes through Terraform or its state."
  type        = string
  default     = "app_admin"
}

variable "multi_az" {
  description = "Run a synchronous standby in a second AZ. Doubles the instance cost; production wants it."
  type        = bool
  default     = false
}

variable "backup_retention_days" {
  description = "Days of automated backups (point-in-time recovery). 0 turns backups off."
  type        = number
  default     = 7
}

variable "deletion_protection" {
  description = "Refuse to delete the instance until this is switched off."
  type        = bool
  default     = false
}

variable "skip_final_snapshot" {
  description = "Skip the snapshot taken on deletion. Leave false for anything that holds data you want back."
  type        = bool
  default     = false
}

variable "tags" {
  description = "Tags applied to every resource in this module."
  type        = map(string)
  default     = {}
}
