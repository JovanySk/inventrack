# --- Chequeo externo de disponibilidad: Lambda cada 5 minutos ---
# Mide desde fuera del servidor si el sitio responde, igual que lo veria un usuario.

data "archive_file" "uptime" {
  type        = "zip"
  source_file = "${path.module}/lambda/uptime.py"
  output_path = "${path.module}/.build/uptime.zip"
}

data "aws_iam_policy_document" "lambda_confianza" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["lambda.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "uptime" {
  name               = "${var.project}-uptime"
  assume_role_policy = data.aws_iam_policy_document.lambda_confianza.json
}

data "aws_iam_policy_document" "uptime" {
  statement {
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = ["${aws_cloudwatch_log_group.uptime.arn}:*"]
  }
  statement {
    actions   = ["cloudwatch:PutMetricData"]
    resources = ["*"]
    condition {
      test     = "StringEquals"
      variable = "cloudwatch:namespace"
      values   = ["InvenTrack"]
    }
  }
}

resource "aws_iam_role_policy" "uptime" {
  name   = "${var.project}-uptime"
  role   = aws_iam_role.uptime.id
  policy = data.aws_iam_policy_document.uptime.json
}

resource "aws_cloudwatch_log_group" "uptime" {
  name              = "/aws/lambda/${var.project}-uptime"
  retention_in_days = 7
}

resource "aws_lambda_function" "uptime" {
  function_name    = "${var.project}-uptime"
  role             = aws_iam_role.uptime.arn
  runtime          = "python3.12"
  handler          = "uptime.handler"
  filename         = data.archive_file.uptime.output_path
  source_code_hash = data.archive_file.uptime.output_base64sha256
  timeout          = 15
  memory_size      = 128
  environment {
    variables = {
      URL = "${local.app_url}/api/health"
    }
  }
  depends_on = [aws_cloudwatch_log_group.uptime]
}

data "aws_iam_policy_document" "scheduler_confianza" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["scheduler.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [local.account_id]
    }
  }
}

resource "aws_iam_role" "scheduler" {
  name               = "${var.project}-scheduler"
  assume_role_policy = data.aws_iam_policy_document.scheduler_confianza.json
}

resource "aws_iam_role_policy" "scheduler" {
  name = "${var.project}-invocar-uptime"
  role = aws_iam_role.scheduler.id
  policy = jsonencode({
    Version   = "2012-10-17"
    Statement = [{ Effect = "Allow", Action = "lambda:InvokeFunction", Resource = aws_lambda_function.uptime.arn }]
  })
}

resource "aws_scheduler_schedule" "uptime" {
  name                = "${var.project}-uptime-5min"
  schedule_expression = "rate(5 minutes)"
  flexible_time_window {
    mode = "OFF"
  }
  target {
    arn      = aws_lambda_function.uptime.arn
    role_arn = aws_iam_role.scheduler.arn
    retry_policy {
      maximum_retry_attempts = 0
    }
  }
}
