# --- CI/CD: GitHub Actions entra a AWS con OIDC (credenciales temporales, sin llaves guardadas) ---

resource "aws_iam_openid_connect_provider" "github" {
  url            = "https://token.actions.githubusercontent.com"
  client_id_list = ["sts.amazonaws.com"]
}

data "aws_iam_policy_document" "github_confianza" {
  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]
    principals {
      type        = "Federated"
      identifiers = [aws_iam_openid_connect_provider.github.arn]
    }
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }
    # Solo el ambiente "produccion" del repositorio puede desplegar.
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:sub"
      values   = ["repo:${var.github_repo}:environment:produccion"]
    }
    # Ademas, solo el workflow deploy.yml de la rama main (un workflow nuevo o de otra rama que
    # use el ambiente produccion no puede asumir el rol). GitHub incluye job_workflow_ref en todos
    # los tokens (en un workflow normal es igual a workflow_ref) y STS lo acepta como llave de
    # condicion para token.actions.githubusercontent.com. Con sub de tipo environment el token no
    # trae la rama en sub, por eso la rama se exige aqui.
    condition {
      test     = "StringLike"
      variable = "token.actions.githubusercontent.com:job_workflow_ref"
      values   = ["${var.github_repo}/.github/workflows/deploy.yml@refs/heads/main"]
    }
  }
}

# Documento de SSM propio: el unico comando que GitHub puede ejecutar en el servidor es deploy.sh
# con un SHA de git de 40 caracteres hexadecimales (sin posibilidad de inyectar otros comandos).
resource "aws_ssm_document" "desplegar" {
  name            = "${var.project}-desplegar"
  document_type   = "Command"
  document_format = "JSON"
  content = jsonencode({
    schemaVersion = "2.2"
    description   = "Despliega en InvenTrack la imagen con la etiqueta indicada (SHA de git de 40 caracteres)"
    parameters = {
      tag = {
        type           = "String"
        description    = "SHA completo del commit (etiqueta de la imagen en ECR)"
        allowedPattern = "^[0-9a-f]{40}$"
      }
    }
    mainSteps = [{
      action = "aws:runShellScript"
      name   = "desplegar"
      inputs = {
        timeoutSeconds = "900"
        runCommand     = ["/opt/inventrack/deploy.sh {{ tag }}"]
      }
    }]
  })
}

resource "aws_iam_role" "github_deploy" {
  name                 = "${var.project}-github-deploy"
  assume_role_policy   = data.aws_iam_policy_document.github_confianza.json
  max_session_duration = 3600
}

data "aws_iam_policy_document" "github_deploy" {
  statement {
    sid       = "LoginECR"
    actions   = ["ecr:GetAuthorizationToken"]
    resources = ["*"]
  }
  statement {
    sid = "SubirImagen"
    actions = [
      "ecr:BatchCheckLayerAvailability", "ecr:BatchGetImage", "ecr:CompleteLayerUpload",
      "ecr:DescribeImages", "ecr:DescribeImageScanFindings", "ecr:GetDownloadUrlForLayer",
      "ecr:InitiateLayerUpload", "ecr:PutImage", "ecr:UploadLayerPart",
    ]
    resources = [aws_ecr_repository.app.arn]
  }
  statement {
    sid     = "EjecutarDeploy"
    actions = ["ssm:SendCommand"]
    resources = [
      aws_instance.web.arn,
      aws_ssm_document.desplegar.arn,
    ]
  }
  statement {
    # Solo lectura: el workflow compara deploy/ del commit con lo que hay en S3 (HeadObject)
    # y falla si difieren. Subirlos sigue siendo trabajo de Terraform, no de GitHub.
    sid       = "VerificarArchivosDeDespliegue"
    actions   = ["s3:GetObject"]
    resources = ["${aws_s3_bucket.app.arn}/deploy/*"]
  }
  statement {
    sid       = "VerResultadoDeploy"
    actions   = ["ssm:GetCommandInvocation", "ssm:ListCommandInvocations"]
    resources = ["*"]
  }
}

resource "aws_iam_role_policy" "github_deploy" {
  name   = "${var.project}-github-deploy"
  role   = aws_iam_role.github_deploy.id
  policy = data.aws_iam_policy_document.github_deploy.json
}
