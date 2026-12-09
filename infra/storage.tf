data "aws_caller_identity" "actual" {}

locals {
  account_id = data.aws_caller_identity.actual.account_id
  bucket     = "${var.project}-${local.account_id}"
}

# --- Registro de imagenes Docker (ECR) ---

resource "aws_ecr_repository" "app" {
  name                 = var.project
  image_tag_mutability = "IMMUTABLE"

  image_scanning_configuration {
    scan_on_push = true # analisis de vulnerabilidades en cada imagen
  }

  encryption_configuration {
    encryption_type = "AES256"
  }
}

resource "aws_ecr_lifecycle_policy" "app" {
  repository = aws_ecr_repository.app.name
  policy = jsonencode({
    rules = [{
      rulePriority = 1
      description  = "Conservar solo las ultimas 10 imagenes"
      selection = {
        tagStatus   = "any"
        countType   = "imageCountMoreThan"
        countNumber = 10
      }
      action = { type = "expire" }
    }]
  })
}

# --- Bucket S3: respaldos de la base de datos y archivos de despliegue ---

resource "aws_s3_bucket" "app" {
  bucket = local.bucket
}

resource "aws_s3_bucket_public_access_block" "app" {
  bucket                  = aws_s3_bucket.app.id
  block_public_acls       = true
  ignore_public_acls      = true
  block_public_policy     = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "app" {
  bucket = aws_s3_bucket.app.id
  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "app" {
  bucket = aws_s3_bucket.app.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_versioning" "app" {
  bucket = aws_s3_bucket.app.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "app" {
  bucket = aws_s3_bucket.app.id

  rule {
    id     = "expirar-respaldos"
    status = "Enabled"
    filter {
      prefix = "backups/"
    }
    expiration {
      days = var.backup_retention_days
    }
    # 30 dias: si alguien con acceso sobreescribe o borra respaldos, las versiones anteriores
    # siguen recuperables un mes (con 7 dias un atacante podia hacerlas desaparecer pronto).
    noncurrent_version_expiration {
      noncurrent_days = 30
    }
  }

  rule {
    id     = "limpiar-versiones-deploy"
    status = "Enabled"
    filter {
      prefix = "deploy/"
    }
    noncurrent_version_expiration {
      noncurrent_days = 14
    }
  }
}

# Solo se aceptan conexiones cifradas (TLS) al bucket.
resource "aws_s3_bucket_policy" "solo_tls" {
  bucket     = aws_s3_bucket.app.id
  depends_on = [aws_s3_bucket_public_access_block.app]
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "DenegarSinTLS"
      Effect    = "Deny"
      Principal = "*"
      Action    = "s3:*"
      Resource  = [aws_s3_bucket.app.arn, "${aws_s3_bucket.app.arn}/*"]
      Condition = { Bool = { "aws:SecureTransport" = "false" } }
    }]
  })
}

# Archivos de despliegue que el servidor descarga en cada deploy.
# Solo Terraform los sube: un cambio en deploy/ llega al servidor despues de `terraform apply`
# (el workflow verifica que S3 coincida con el commit y falla si no). Asi el rol de GitHub no puede
# escribir scripts que corren como root en el servidor.
locals {
  deploy_files = {
    "compose.yml"  = "${path.module}/../deploy/compose.yml"
    "Caddyfile"    = "${path.module}/../deploy/Caddyfile"
    "deploy.sh"    = "${path.module}/../deploy/deploy.sh"
    "backup.sh"    = "${path.module}/../deploy/backup.sh"
    "restore.sh"   = "${path.module}/../deploy/restore.sh"
    "db-init.sh"   = "${path.module}/../deploy/db-init.sh"
    "lib.sh"       = "${path.module}/../deploy/lib.sh"
    "cwagent.json" = "${path.module}/../deploy/cwagent.json"
    # Credenciales temporales solo de SES para la app (las renueva un timer de systemd cada 15 min).
    "app-credenciales.sh" = "${path.module}/../deploy/app-credenciales.sh"
    # Endurecimiento del servidor (lo ejecuta el bootstrap despues de descargar estos archivos).
    "host-hardening.sh" = "${path.module}/../deploy/host-hardening.sh"
  }
}

resource "aws_s3_object" "deploy" {
  for_each = local.deploy_files
  bucket   = aws_s3_bucket.app.id
  key      = "deploy/${each.key}"
  source   = each.value
  etag     = filemd5(each.value)
}
