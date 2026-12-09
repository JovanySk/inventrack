# Controles de seguridad de la cuenta (todos sin costo o de centavos al mes).

# Auditoria: CloudTrail registra cada llamada a la API de AWS (quien hizo que y cuando).
# El primer trail de eventos de administracion es gratis; solo se paga el almacenamiento en S3 (centavos).
resource "aws_s3_bucket" "auditoria" {
  bucket        = "${var.project}-auditoria-${data.aws_caller_identity.actual.account_id}"
  force_destroy = false
}

resource "aws_s3_bucket_public_access_block" "auditoria" {
  bucket                  = aws_s3_bucket.auditoria.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_server_side_encryption_configuration" "auditoria" {
  bucket = aws_s3_bucket.auditoria.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

# Versionado: si alguien borra o sobreescribe registros de auditoria, la version anterior se conserva.
resource "aws_s3_bucket_versioning" "auditoria" {
  bucket = aws_s3_bucket.auditoria.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "auditoria" {
  bucket     = aws_s3_bucket.auditoria.id
  depends_on = [aws_s3_bucket_versioning.auditoria]
  rule {
    id     = "expirar-365-dias"
    status = "Enabled"
    filter {}
    expiration {
      days = 365
    }
    noncurrent_version_expiration {
      noncurrent_days = 90
    }
  }
}

locals {
  # ARN del trail armado a mano (no con aws_cloudtrail.auditoria.arn) para evitar un ciclo:
  # el trail depende de la politica del bucket y la politica necesita el ARN del trail.
  trail_arn = "arn:aws:cloudtrail:${var.region}:${data.aws_caller_identity.actual.account_id}:trail/${var.project}-auditoria"
}

data "aws_iam_policy_document" "auditoria" {
  statement {
    sid       = "CloudTrailRevisaAcl"
    actions   = ["s3:GetBucketAcl"]
    resources = [aws_s3_bucket.auditoria.arn]
    principals {
      type        = "Service"
      identifiers = ["cloudtrail.amazonaws.com"]
    }
    # Solo nuestro trail (evita que el trail de otra cuenta escriba en este bucket).
    condition {
      test     = "StringEquals"
      variable = "aws:SourceArn"
      values   = [local.trail_arn]
    }
  }
  statement {
    sid       = "CloudTrailEscribe"
    actions   = ["s3:PutObject"]
    resources = ["${aws_s3_bucket.auditoria.arn}/AWSLogs/${data.aws_caller_identity.actual.account_id}/*"]
    principals {
      type        = "Service"
      identifiers = ["cloudtrail.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "s3:x-amz-acl"
      values   = ["bucket-owner-full-control"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceArn"
      values   = [local.trail_arn]
    }
  }
  statement {
    sid       = "SoloTLS"
    effect    = "Deny"
    actions   = ["s3:*"]
    resources = [aws_s3_bucket.auditoria.arn, "${aws_s3_bucket.auditoria.arn}/*"]
    principals {
      type        = "*"
      identifiers = ["*"]
    }
    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
}

resource "aws_s3_bucket_policy" "auditoria" {
  bucket = aws_s3_bucket.auditoria.id
  policy = data.aws_iam_policy_document.auditoria.json
}

resource "aws_cloudtrail" "auditoria" {
  name                          = "${var.project}-auditoria"
  s3_bucket_name                = aws_s3_bucket.auditoria.id
  is_multi_region_trail         = true
  include_global_service_events = true
  enable_log_file_validation    = true
  depends_on                    = [aws_s3_bucket_policy.auditoria]
}

# Bloqueo de acceso publico a S3 en TODA la cuenta (ningun bucket puede volverse publico por error)
resource "aws_s3_account_public_access_block" "cuenta" {
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# Todo disco EBS nuevo se cifra por defecto
resource "aws_ebs_encryption_by_default" "cuenta" {
  enabled = true
}

# Politica de contrasenas para usuarios IAM
resource "aws_iam_account_password_policy" "cuenta" {
  minimum_password_length        = 14
  require_lowercase_characters   = true
  require_uppercase_characters   = true
  require_numbers                = true
  require_symbols                = true
  allow_users_to_change_password = true
  password_reuse_prevention      = 12
}

# IAM Access Analyzer: avisa si algun recurso queda compartido fuera de la cuenta (gratis)
resource "aws_accessanalyzer_analyzer" "cuenta" {
  analyzer_name = "${var.project}-cuenta"
  type          = "ACCOUNT"
}

# GuardDuty: deteccion de amenazas (escaneos, accesos sospechosos, mineria, credenciales robadas).
# Solo las fuentes basicas (CloudTrail, flujos de VPC, DNS) y los inicios de sesion de RDS;
# las protecciones de pago extra (malware en EBS, S3 data events, runtime, EKS, Lambda) quedan apagadas.
resource "aws_guardduty_detector" "principal" {
  enable                       = true
  finding_publishing_frequency = "FIFTEEN_MINUTES"
}

resource "aws_guardduty_detector_feature" "rds" {
  detector_id = aws_guardduty_detector.principal.id
  name        = "RDS_LOGIN_EVENTS"
  status      = "ENABLED"
}

resource "aws_guardduty_detector_feature" "apagadas" {
  for_each    = toset(["S3_DATA_EVENTS", "EBS_MALWARE_PROTECTION", "EKS_AUDIT_LOGS", "LAMBDA_NETWORK_LOGS", "RUNTIME_MONITORING"])
  detector_id = aws_guardduty_detector.principal.id
  name        = each.key
  status      = "DISABLED"
}

# Hallazgos de severidad media o alta llegan al correo de alarmas
resource "aws_cloudwatch_event_rule" "guardduty" {
  name        = "${var.project}-guardduty-hallazgos"
  description = "Hallazgos de GuardDuty con severidad 4 o mayor"
  event_pattern = jsonencode({
    source        = ["aws.guardduty"]
    "detail-type" = ["GuardDuty Finding"]
    detail        = { severity = [{ numeric = [">=", 4] }] }
  })
}

resource "aws_cloudwatch_event_target" "guardduty" {
  rule      = aws_cloudwatch_event_rule.guardduty.name
  target_id = "correo"
  arn       = aws_sns_topic.alarmas.arn
  input_transformer {
    input_paths = {
      tipo      = "$.detail.type"
      severidad = "$.detail.severity"
      resumen   = "$.detail.description"
      region    = "$.region"
    }
    input_template = "\"GuardDuty (severidad <severidad>) en <region>: <tipo>. <resumen>\""
  }
}

data "aws_iam_policy_document" "sns_alarmas" {
  statement {
    sid       = "CloudWatchPublica"
    actions   = ["sns:Publish"]
    resources = [aws_sns_topic.alarmas.arn]
    principals {
      type        = "Service"
      identifiers = ["cloudwatch.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [data.aws_caller_identity.actual.account_id]
    }
  }
  statement {
    sid       = "EventBridgePublica"
    actions   = ["sns:Publish"]
    resources = [aws_sns_topic.alarmas.arn]
    principals {
      type        = "Service"
      identifiers = ["events.amazonaws.com"]
    }
    condition {
      test     = "ArnEquals"
      variable = "aws:SourceArn"
      values   = [aws_cloudwatch_event_rule.guardduty.arn]
    }
  }
  statement {
    sid       = "CuentaAdministra"
    actions   = ["sns:GetTopicAttributes", "sns:SetTopicAttributes", "sns:Subscribe", "sns:ListSubscriptionsByTopic", "sns:Publish"]
    resources = [aws_sns_topic.alarmas.arn]
    principals {
      type        = "AWS"
      identifiers = ["arn:aws:iam::${data.aws_caller_identity.actual.account_id}:root"]
    }
  }
}

resource "aws_sns_topic_policy" "alarmas" {
  arn    = aws_sns_topic.alarmas.arn
  policy = data.aws_iam_policy_document.sns_alarmas.json
}
