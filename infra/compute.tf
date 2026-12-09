# --- Rol IAM del servidor: solo los permisos que necesita (minimo privilegio) ---

data "aws_iam_policy_document" "ec2_confianza" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "ec2" {
  name               = "${var.project}-ec2"
  assume_role_policy = data.aws_iam_policy_document.ec2_confianza.json
}

# Administracion por Session Manager (sin SSH ni llaves) y agente de CloudWatch.
resource "aws_iam_role_policy_attachment" "ssm" {
  role       = aws_iam_role.ec2.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_role_policy_attachment" "cwagent" {
  role       = aws_iam_role.ec2.name
  policy_arn = "arn:aws:iam::aws:policy/CloudWatchAgentServerPolicy"
}

data "aws_iam_policy_document" "ec2_app" {
  statement {
    sid       = "DescargarImagenes"
    actions   = ["ecr:GetAuthorizationToken"]
    resources = ["*"]
  }
  statement {
    sid       = "LeerRepositorio"
    actions   = ["ecr:BatchGetImage", "ecr:GetDownloadUrlForLayer", "ecr:BatchCheckLayerAvailability"]
    resources = [aws_ecr_repository.app.arn]
  }
  statement {
    sid       = "ArchivosDeDespliegue"
    actions   = ["s3:GetObject"]
    resources = ["${aws_s3_bucket.app.arn}/deploy/*"]
  }
  statement {
    sid       = "Respaldos"
    actions   = ["s3:PutObject", "s3:GetObject"]
    resources = ["${aws_s3_bucket.app.arn}/backups/*"]
  }
  statement {
    sid       = "ListarRespaldos"
    actions   = ["s3:ListBucket"]
    resources = [aws_s3_bucket.app.arn]
    condition {
      test     = "StringLike"
      variable = "s3:prefix"
      values   = ["backups/*", "deploy/*"]
    }
  }
  statement {
    sid       = "LeerSecretosApp"
    actions   = ["ssm:GetParameter", "ssm:GetParameters"]
    resources = ["arn:aws:ssm:${var.region}:${local.account_id}:parameter/${var.project}/*"]
  }
  statement {
    sid       = "GuardarVersionDesplegada"
    actions   = ["ssm:PutParameter"]
    resources = [aws_ssm_parameter.image_tag.arn]
  }
  statement {
    sid       = "LeerSecretoMaestroDB"
    actions   = ["secretsmanager:GetSecretValue"]
    resources = [aws_db_instance.principal.master_user_secret[0].secret_arn]
  }
  statement {
    # El host obtiene credenciales temporales del rol de correo y se las pasa a la app en un archivo
    # (app-credenciales.sh). La app ya no usa el rol de la instancia: IMDS esta cerrado a los contenedores.
    sid       = "CredencialesDeCorreoParaLaApp"
    actions   = ["sts:AssumeRole"]
    resources = [aws_iam_role.app_correo.arn]
  }
  statement {
    # El agente de SSM envia aqui la salida de cada despliegue (documento inventrack-desplegar).
    sid       = "LogsDeDespliegue"
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents", "logs:DescribeLogStreams"]
    resources = [aws_cloudwatch_log_group.despliegues.arn, "${aws_cloudwatch_log_group.despliegues.arn}:log-stream:*"]
  }
  statement {
    sid       = "MetricaDeRespaldo"
    actions   = ["cloudwatch:PutMetricData"]
    resources = ["*"]
    condition {
      test     = "StringEquals"
      variable = "cloudwatch:namespace"
      values   = ["InvenTrack"]
    }
  }
}

# --- Rol de la app (contenedor): solo enviar correo por SES ---
# El contenedor de la app no puede llegar a IMDS (hop limit 1 y guardia de iptables), asi que nunca
# ve las credenciales del rol de la instancia (secreto maestro de RDS, respaldos, contrasenas en SSM).
# El host asume este rol cada 15 minutos y deja las credenciales temporales en un archivo que la app
# lee con credential_process (ver deploy/app-credenciales.sh).

data "aws_iam_policy_document" "app_correo_confianza" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "AWS"
      identifiers = [aws_iam_role.ec2.arn]
    }
  }
}

resource "aws_iam_role" "app_correo" {
  name                 = "${var.project}-app-correo"
  assume_role_policy   = data.aws_iam_policy_document.app_correo_confianza.json
  max_session_duration = 3600
}

data "aws_iam_policy_document" "app_correo" {
  statement {
    sid       = "EnviarCorreos"
    actions   = ["ses:SendEmail", "ses:SendRawEmail"]
    resources = ["*"]
    condition {
      test     = "StringEquals"
      variable = "ses:FromAddress"
      values   = [var.alert_email]
    }
  }
}

resource "aws_iam_role_policy" "app_correo" {
  name   = "${var.project}-app-correo"
  role   = aws_iam_role.app_correo.id
  policy = data.aws_iam_policy_document.app_correo.json
}

resource "aws_iam_role_policy" "ec2_app" {
  name   = "${var.project}-app"
  role   = aws_iam_role.ec2.id
  policy = data.aws_iam_policy_document.ec2_app.json
}

resource "aws_iam_instance_profile" "ec2" {
  name = "${var.project}-ec2"
  role = aws_iam_role.ec2.name
}

# --- Servidor EC2 ---

data "aws_ssm_parameter" "al2023" {
  name = "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64"
}

resource "aws_eip" "web" {
  domain = "vpc"
  tags   = { Name = "${var.project}-ip" }
}

locals {
  # Dominio gratuito que apunta a la IP fija (sslip.io resuelve el nombre a la IP que contiene).
  domain  = "inventrack.${aws_eip.web.public_ip}.sslip.io"
  app_url = "https://${local.domain}"
}

data "cloudinit_config" "web" {
  gzip          = true
  base64_encode = true

  part {
    content_type = "text/x-shellscript"
    content = templatefile("${path.module}/templates/bootstrap.sh.tftpl", {
      region = var.region
      bucket = aws_s3_bucket.app.id
      domain = local.domain
    })
  }
}

resource "aws_instance" "web" {
  ami                    = data.aws_ssm_parameter.al2023.value
  instance_type          = var.instance_type
  subnet_id              = aws_subnet.publica[0].id
  vpc_security_group_ids = [aws_security_group.web.id]
  iam_instance_profile   = aws_iam_instance_profile.ec2.name
  user_data_base64       = data.cloudinit_config.web.rendered
  monitoring             = false # monitoreo detallado cuesta; con 5 min basta

  # Solo IMDSv2 (protege contra robo de credenciales por SSRF).
  # hop limit 1: la respuesta del token no cruza el NAT de Docker, asi que ningun contenedor puede
  # obtener credenciales del rol de la instancia (falla cerrado aunque la guardia de iptables no corra).
  # La app recibe credenciales propias, solo para SES (rol app_correo).
  metadata_options {
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
    http_endpoint               = "enabled"
  }

  root_block_device {
    volume_type           = "gp3"
    volume_size           = 20
    encrypted             = true
    delete_on_termination = true
  }

  credit_specification {
    cpu_credits = "standard" # sin cargos extra por rafagas de CPU
  }

  lifecycle {
    ignore_changes = [ami, user_data_base64]
  }

  tags = { Name = "${var.project}-web" }

  # El arranque (bootstrap) necesita red, permisos IAM y los archivos en S3 desde el primer segundo.
  depends_on = [
    aws_vpc_security_group_egress_rule.web_salida,
    aws_route_table_association.publica,
    aws_iam_role_policy.ec2_app,
    aws_iam_role_policy_attachment.ssm,
    aws_iam_role_policy_attachment.cwagent,
    aws_s3_object.deploy,
  ]
}

resource "aws_eip_association" "web" {
  instance_id   = aws_instance.web.id
  allocation_id = aws_eip.web.id
}

# --- Parametros que lee deploy.sh ---

resource "aws_ssm_parameter" "config" {
  for_each = {
    app_url     = local.app_url
    domain      = local.domain
    alert_email = var.alert_email
    ecr_repo    = aws_ecr_repository.app.repository_url
    db_host     = aws_db_instance.principal.address
    db_name     = aws_db_instance.principal.db_name
    db_secret   = aws_db_instance.principal.master_user_secret[0].secret_arn
    bucket      = aws_s3_bucket.app.id
    # Rol que el host asume para dar a la app credenciales solo de SES (app-credenciales.sh)
    app_correo_role = aws_iam_role.app_correo.arn
  }
  name  = "/${var.project}/config/${each.key}"
  type  = "String"
  value = each.value
}
