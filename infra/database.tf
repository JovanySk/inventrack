# --- Base de datos: Amazon RDS PostgreSQL en subredes privadas ---

resource "aws_db_subnet_group" "principal" {
  name       = "${var.project}-db"
  subnet_ids = aws_subnet.privada[*].id
  tags       = { Name = "${var.project}-db" }
}

resource "aws_db_parameter_group" "pg16" {
  name   = "${var.project}-pg16"
  family = "postgres16"

  # Rechazar cualquier conexion sin SSL.
  parameter {
    name         = "rds.force_ssl"
    value        = "1"
    apply_method = "pending-reboot"
  }

  # Registrar consultas lentas (mas de 1 s) para diagnostico.
  parameter {
    name  = "log_min_duration_statement"
    value = "1000"
  }
}

resource "aws_db_instance" "principal" {
  identifier     = "${var.project}-db"
  engine         = "postgres"
  engine_version = var.db_engine_version
  instance_class = var.db_instance_class

  allocated_storage     = var.db_allocated_storage
  max_allocated_storage = 0 # sin autoescalado de disco: costo predecible
  storage_type          = "gp3"
  storage_encrypted     = true

  db_name  = "inventario_db"
  username = "inventrack_admin"
  # La contrasena maestra la genera y rota RDS en AWS Secrets Manager: nunca pasa por Terraform ni por el codigo.
  manage_master_user_password = true

  db_subnet_group_name   = aws_db_subnet_group.principal.name
  vpc_security_group_ids = [aws_security_group.db.id]
  parameter_group_name   = aws_db_parameter_group.pg16.name
  publicly_accessible    = false
  multi_az               = false

  backup_retention_period    = 7
  backup_window              = "08:00-08:30" # 02:00 hora de Mexico
  maintenance_window         = "sun:09:00-sun:09:30"
  auto_minor_version_upgrade = true
  copy_tags_to_snapshot      = true

  enabled_cloudwatch_logs_exports = ["postgresql"]

  deletion_protection       = true
  skip_final_snapshot       = false
  final_snapshot_identifier = "${var.project}-db-final"

  tags = { Name = "${var.project}-db" }
}

resource "aws_cloudwatch_log_group" "rds" {
  name              = "/aws/rds/instance/${var.project}-db/postgresql"
  retention_in_days = 14
}

# --- Secretos de la aplicacion en SSM Parameter Store (SecureString, sin costo) ---
# Nota: random_password guarda el valor en el estado de Terraform. El estado vive en un bucket S3
# privado, cifrado y versionado (ver backend en versions.tf) y debe tratarse como material
# sensible: solo el administrador tiene acceso. No se cambia a recursos ephemeral porque el estado
# ya existe y cambiarlo regeneraria las contrasenas en produccion.

resource "random_password" "jwt" {
  length  = 64
  special = false
}

resource "random_password" "db_app" {
  length  = 40
  special = false
}

resource "aws_ssm_parameter" "jwt_secret" {
  name  = "/${var.project}/jwt_secret"
  type  = "SecureString"
  value = random_password.jwt.result
}

# Usuario de la aplicacion con permisos minimos (no es el usuario maestro).
resource "aws_ssm_parameter" "db_app_password" {
  name  = "/${var.project}/db_app_password"
  type  = "SecureString"
  value = random_password.db_app.result
}

# Contrasenas de las cuentas admin y empleado en produccion (las de db/init.sql solo sirven en local).
# La cuenta demo (solo lectura) conserva su contrasena publica a proposito.
resource "random_password" "cuentas" {
  for_each = toset(["admin", "empleado"])
  length   = 20
  special  = false
}

resource "aws_ssm_parameter" "cuentas" {
  for_each = random_password.cuentas
  name     = "/${var.project}/cuentas/${each.key}_password"
  type     = "SecureString"
  value    = each.value.result
}

# Etiqueta de la imagen que esta en produccion (la actualiza deploy.sh).
resource "aws_ssm_parameter" "image_tag" {
  name  = "/${var.project}/image_tag"
  type  = "String"
  value = "ninguna"

  lifecycle {
    ignore_changes = [value]
  }
}
