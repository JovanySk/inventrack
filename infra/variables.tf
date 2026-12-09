variable "region" {
  description = "Region de AWS"
  type        = string
  default     = "us-east-2"
}

variable "project" {
  description = "Prefijo para nombrar recursos"
  type        = string
  default     = "inventrack"
}

variable "alert_email" {
  description = "Correo que recibe alarmas de operacion y alertas de stock"
  type        = string
}

variable "github_repo" {
  description = "Repositorio de GitHub (owner/nombre) autorizado a desplegar por OIDC"
  type        = string
  default     = "JovanySk/inventrack"
}

variable "instance_type" {
  description = "Tipo de instancia EC2 (elegible para la capa gratuita)"
  type        = string
  default     = "t3.micro"
}

variable "db_instance_class" {
  description = "Clase de la instancia RDS"
  type        = string
  default     = "db.t4g.micro"
}

variable "db_engine_version" {
  description = "Version de PostgreSQL en RDS"
  type        = string
  default     = "16.16"
}

variable "db_allocated_storage" {
  description = "Almacenamiento de RDS en GB"
  type        = number
  default     = 20
}

variable "backup_retention_days" {
  description = "Dias que se guardan los respaldos diarios en S3"
  type        = number
  default     = 30
}

variable "vpc_cidr" {
  description = "Bloque CIDR de la VPC"
  type        = string
  default     = "10.20.0.0/16"
}
