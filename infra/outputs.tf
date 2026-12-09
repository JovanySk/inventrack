output "url" {
  description = "URL publica de la aplicacion"
  value       = local.app_url
}

output "ip_publica" {
  value = aws_eip.web.public_ip
}

output "instance_id" {
  value = aws_instance.web.id
}

output "ecr_repositorio" {
  value = aws_ecr_repository.app.repository_url
}

output "rds_endpoint" {
  value = aws_db_instance.principal.address
}

output "bucket" {
  value = aws_s3_bucket.app.id
}

output "github_deploy_role_arn" {
  description = "Va en la variable (vars) AWS_DEPLOY_ROLE_ARN del ambiente produccion en GitHub (no es secreto)"
  value       = aws_iam_role.github_deploy.arn
}

output "dashboard" {
  value = "https://${var.region}.console.aws.amazon.com/cloudwatch/home?region=${var.region}#dashboards/dashboard/${aws_cloudwatch_dashboard.operacion.dashboard_name}"
}

output "conectar_por_ssm" {
  description = "Abrir una terminal en el servidor sin SSH"
  value       = "aws ssm start-session --target ${aws_instance.web.id} --region ${var.region}"
}

output "documento_despliegue" {
  description = "Documento de SSM que ejecuta GitHub Actions para desplegar"
  value       = aws_ssm_document.desplegar.name
}
