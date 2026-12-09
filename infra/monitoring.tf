# --- Notificaciones: SNS -> correo ---

resource "aws_sns_topic" "alarmas" {
  name = "${var.project}-alarmas"
}

resource "aws_sns_topic_subscription" "correo" {
  topic_arn = aws_sns_topic.alarmas.arn
  protocol  = "email"
  endpoint  = var.alert_email
}

# --- Correo de la aplicacion: identidad verificada en Amazon SES ---

resource "aws_sesv2_email_identity" "alertas" {
  email_identity = var.alert_email
}

# --- Logs ---

resource "aws_cloudwatch_log_group" "app" {
  name              = "/${var.project}/app"
  retention_in_days = 30
}

resource "aws_cloudwatch_log_group" "caddy" {
  name              = "/${var.project}/caddy"
  retention_in_days = 14
}

resource "aws_cloudwatch_log_group" "sistema" {
  name              = "/${var.project}/sistema"
  retention_in_days = 14
}

# Salida completa de cada despliegue (SSM Run Command la envia aqui; GitHub Actions solo muestra
# el estado y un resumen, para no exponer la salida entera en los logs publicos del workflow).
resource "aws_cloudwatch_log_group" "despliegues" {
  name              = "/${var.project}/despliegues"
  retention_in_days = 30
}

# Cuenta los errores de la app (logs JSON de pino con level ERROR).
resource "aws_cloudwatch_log_metric_filter" "errores" {
  name           = "${var.project}-errores-app"
  log_group_name = aws_cloudwatch_log_group.app.name
  pattern        = "{ $.level = \"ERROR\" || $.level = \"FATAL\" }"
  metric_transformation {
    name          = "ErroresApp"
    namespace     = "InvenTrack"
    value         = "1"
    default_value = "0"
  }
}

# Cuenta respuestas 5xx del proxy (Caddy registra en JSON).
resource "aws_cloudwatch_log_metric_filter" "http_5xx" {
  name           = "${var.project}-http-5xx"
  log_group_name = aws_cloudwatch_log_group.caddy.name
  pattern        = "{ $.status >= 500 }"
  metric_transformation {
    name          = "Respuestas5xx"
    namespace     = "InvenTrack"
    value         = "1"
    default_value = "0"
  }
}

# --- Alarmas (11: 10 en la capa gratuita de CloudWatch; la undecima cuesta 0.10 USD al mes) ---

locals {
  sns = [aws_sns_topic.alarmas.arn]
}

resource "aws_cloudwatch_metric_alarm" "ec2_cpu" {
  alarm_name          = "${var.project}-ec2-cpu-alta"
  alarm_description   = "CPU del servidor arriba de 80 % por 15 minutos. Runbook: docs/aws/RUNBOOK.md#cpu-alta"
  namespace           = "AWS/EC2"
  metric_name         = "CPUUtilization"
  dimensions          = { InstanceId = aws_instance.web.id }
  statistic           = "Average"
  period              = 300
  evaluation_periods  = 3
  threshold           = 80
  comparison_operator = "GreaterThanThreshold"
  alarm_actions       = local.sns
  ok_actions          = local.sns
}

resource "aws_cloudwatch_metric_alarm" "ec2_falla_sistema" {
  alarm_name          = "${var.project}-ec2-falla-hardware"
  alarm_description   = "Falla del hardware de AWS: la instancia se recupera sola en otro host. Runbook: docs/aws/RUNBOOK.md#instancia-caida"
  namespace           = "AWS/EC2"
  metric_name         = "StatusCheckFailed_System"
  dimensions          = { InstanceId = aws_instance.web.id }
  statistic           = "Maximum"
  period              = 60
  evaluation_periods  = 2
  threshold           = 0
  comparison_operator = "GreaterThanThreshold"
  alarm_actions       = concat(local.sns, ["arn:aws:automate:${var.region}:ec2:recover"])
  ok_actions          = local.sns
}

resource "aws_cloudwatch_metric_alarm" "ec2_falla_instancia" {
  alarm_name          = "${var.project}-ec2-falla-instancia"
  alarm_description   = "El sistema operativo no responde: se reinicia la instancia. Runbook: docs/aws/RUNBOOK.md#instancia-caida"
  namespace           = "AWS/EC2"
  metric_name         = "StatusCheckFailed_Instance"
  dimensions          = { InstanceId = aws_instance.web.id }
  statistic           = "Maximum"
  period              = 60
  evaluation_periods  = 3
  threshold           = 0
  comparison_operator = "GreaterThanThreshold"
  alarm_actions       = concat(local.sns, ["arn:aws:automate:${var.region}:ec2:reboot"])
  ok_actions          = local.sns
}

resource "aws_cloudwatch_metric_alarm" "ec2_memoria" {
  alarm_name          = "${var.project}-ec2-memoria-alta"
  alarm_description   = "Memoria arriba de 90 % por 10 minutos. Runbook: docs/aws/RUNBOOK.md#memoria-alta"
  namespace           = "CWAgent"
  metric_name         = "mem_used_percent"
  dimensions          = { InstanceId = aws_instance.web.id }
  statistic           = "Average"
  period              = 300
  evaluation_periods  = 2
  threshold           = 90
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "breaching"
  alarm_actions       = local.sns
  ok_actions          = local.sns
}

resource "aws_cloudwatch_metric_alarm" "ec2_disco" {
  alarm_name          = "${var.project}-ec2-disco-lleno"
  alarm_description   = "Disco raiz arriba de 80 %. Runbook: docs/aws/RUNBOOK.md#disco-lleno"
  namespace           = "CWAgent"
  metric_name         = "disk_used_percent"
  dimensions          = { InstanceId = aws_instance.web.id, path = "/" }
  statistic           = "Maximum"
  period              = 300
  evaluation_periods  = 1
  threshold           = 80
  comparison_operator = "GreaterThanThreshold"
  alarm_actions       = local.sns
  ok_actions          = local.sns
}

resource "aws_cloudwatch_metric_alarm" "rds_cpu" {
  alarm_name          = "${var.project}-rds-cpu-alta"
  alarm_description   = "CPU de la base de datos arriba de 80 % por 15 minutos. Runbook: docs/aws/RUNBOOK.md#base-de-datos"
  namespace           = "AWS/RDS"
  metric_name         = "CPUUtilization"
  dimensions          = { DBInstanceIdentifier = aws_db_instance.principal.identifier }
  statistic           = "Average"
  period              = 300
  evaluation_periods  = 3
  threshold           = 80
  comparison_operator = "GreaterThanThreshold"
  alarm_actions       = local.sns
  ok_actions          = local.sns
}

resource "aws_cloudwatch_metric_alarm" "rds_espacio" {
  alarm_name          = "${var.project}-rds-espacio-bajo"
  alarm_description   = "Quedan menos de 2 GB libres en la base de datos. Runbook: docs/aws/RUNBOOK.md#base-de-datos"
  namespace           = "AWS/RDS"
  metric_name         = "FreeStorageSpace"
  dimensions          = { DBInstanceIdentifier = aws_db_instance.principal.identifier }
  statistic           = "Minimum"
  period              = 300
  evaluation_periods  = 1
  threshold           = 2147483648
  comparison_operator = "LessThanThreshold"
  alarm_actions       = local.sns
  ok_actions          = local.sns
}

# Las instancias t4g de RDS siempre estan en modo unlimited: si la CPU agota sus creditos, AWS
# cobra creditos extra. Esta alarma avisa en cuanto se cobre cualquier credito excedente.
resource "aws_cloudwatch_metric_alarm" "rds_creditos_cobrados" {
  alarm_name          = "${var.project}-rds-creditos-cpu-cobrados"
  alarm_description   = "La base de datos agoto sus creditos de CPU y AWS esta cobrando creditos extra (modo unlimited). Runbook: docs/aws/RUNBOOK.md#base-de-datos"
  namespace           = "AWS/RDS"
  metric_name         = "CPUSurplusCreditsCharged"
  dimensions          = { DBInstanceIdentifier = aws_db_instance.principal.identifier }
  statistic           = "Sum"
  period              = 3600
  evaluation_periods  = 1
  threshold           = 0
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = local.sns
  ok_actions          = local.sns
}

resource "aws_cloudwatch_metric_alarm" "disponibilidad" {
  alarm_name          = "${var.project}-sitio-caido"
  alarm_description   = "El chequeo externo de /api/health fallo 2 veces seguidas (10 min). Runbook: docs/aws/RUNBOOK.md#sitio-caido"
  namespace           = "InvenTrack"
  metric_name         = "Disponible"
  dimensions          = { Endpoint = "health" }
  statistic           = "Minimum"
  period              = 300
  evaluation_periods  = 2
  threshold           = 1
  comparison_operator = "LessThanThreshold"
  treat_missing_data  = "breaching"
  alarm_actions       = local.sns
  ok_actions          = local.sns
}

resource "aws_cloudwatch_metric_alarm" "errores_app" {
  alarm_name          = "${var.project}-errores-app"
  alarm_description   = "Mas de 5 errores de la aplicacion en 5 minutos. Runbook: docs/aws/RUNBOOK.md#errores-app"
  namespace           = "InvenTrack"
  metric_name         = "ErroresApp"
  statistic           = "Sum"
  period              = 300
  evaluation_periods  = 1
  threshold           = 5
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = local.sns
  ok_actions          = local.sns
}

resource "aws_cloudwatch_metric_alarm" "respaldo" {
  alarm_name        = "${var.project}-respaldo-fallido"
  alarm_description = "No hay respaldo exitoso de la base en las ultimas 26 horas. Runbook: docs/aws/RUNBOOK.md#respaldo"
  namespace         = "InvenTrack"
  # El servidor publica cada hora cuantas horas lleva sin un respaldo exitoso.
  metric_name         = "HorasDesdeUltimoRespaldo"
  statistic           = "Maximum"
  period              = 3600
  evaluation_periods  = 2
  threshold           = 26
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "breaching"
  alarm_actions       = local.sns
  ok_actions          = local.sns
}

# --- Tablero de operacion ---

resource "aws_cloudwatch_dashboard" "operacion" {
  dashboard_name = "${var.project}-operacion"
  dashboard_body = jsonencode({
    widgets = [
      {
        type = "metric", x = 0, y = 0, width = 8, height = 6
        properties = {
          title   = "Disponibilidad (chequeo externo cada 5 min)"
          region  = var.region
          view    = "singleValue"
          stat    = "Average"
          period  = 2592000
          metrics = [[{ expression = "m1*100", label = "Disponibilidad % (30 dias)", id = "e1" }], ["InvenTrack", "Disponible", "Endpoint", "health", { id = "m1", visible = false }]]
        }
      },
      {
        type = "metric", x = 8, y = 0, width = 16, height = 6
        properties = {
          title   = "Latencia de /api/health (ms)"
          region  = var.region
          stat    = "Average"
          period  = 300
          metrics = [["InvenTrack", "LatenciaMs", "Endpoint", "health"]]
        }
      },
      {
        type = "metric", x = 0, y = 6, width = 12, height = 6
        properties = {
          title  = "Servidor: CPU, memoria y disco (%)"
          region = var.region
          stat   = "Average"
          period = 300
          metrics = [
            ["AWS/EC2", "CPUUtilization", "InstanceId", aws_instance.web.id],
            ["CWAgent", "mem_used_percent", "InstanceId", aws_instance.web.id],
            ["CWAgent", "disk_used_percent", "InstanceId", aws_instance.web.id, "path", "/"],
          ]
        }
      },
      {
        type = "metric", x = 12, y = 6, width = 12, height = 6
        properties = {
          title  = "Base de datos: CPU % y conexiones"
          region = var.region
          stat   = "Average"
          period = 300
          metrics = [
            ["AWS/RDS", "CPUUtilization", "DBInstanceIdentifier", aws_db_instance.principal.identifier],
            ["AWS/RDS", "DatabaseConnections", "DBInstanceIdentifier", aws_db_instance.principal.identifier, { yAxis = "right" }],
          ]
        }
      },
      {
        type = "metric", x = 0, y = 12, width = 12, height = 6
        properties = {
          title  = "Errores de la app y respuestas 5xx"
          region = var.region
          stat   = "Sum"
          period = 300
          metrics = [
            ["InvenTrack", "ErroresApp"],
            ["InvenTrack", "Respuestas5xx"],
          ]
        }
      },
      {
        type = "alarm", x = 12, y = 12, width = 12, height = 6
        properties = {
          title = "Estado de las alarmas"
          alarms = [
            aws_cloudwatch_metric_alarm.disponibilidad.arn,
            aws_cloudwatch_metric_alarm.errores_app.arn,
            aws_cloudwatch_metric_alarm.ec2_cpu.arn,
            aws_cloudwatch_metric_alarm.ec2_memoria.arn,
            aws_cloudwatch_metric_alarm.ec2_disco.arn,
            aws_cloudwatch_metric_alarm.ec2_falla_sistema.arn,
            aws_cloudwatch_metric_alarm.ec2_falla_instancia.arn,
            aws_cloudwatch_metric_alarm.rds_cpu.arn,
            aws_cloudwatch_metric_alarm.rds_espacio.arn,
            aws_cloudwatch_metric_alarm.rds_creditos_cobrados.arn,
            aws_cloudwatch_metric_alarm.respaldo.arn,
          ]
        }
      },
      {
        type = "log", x = 0, y = 18, width = 24, height = 6
        properties = {
          title  = "Ultimos errores de la aplicacion"
          region = var.region
          view   = "table"
          query  = "SOURCE '${aws_cloudwatch_log_group.app.name}' | fields @timestamp, msg, path, requestId | filter level = 'ERROR' | sort @timestamp desc | limit 20"
        }
      },
    ]
  })
}
