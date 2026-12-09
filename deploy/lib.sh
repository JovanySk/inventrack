#!/bin/bash
# Funciones comunes para los scripts del servidor.
set -euo pipefail

APP_DIR=/opt/inventrack
STATE_DIR=/var/lib/inventrack
PROJECT=inventrack

TOKEN=$(curl -fsS -X PUT "http://169.254.169.254/latest/api/token" -H "X-aws-ec2-metadata-token-ttl-seconds: 300")
REGION=$(curl -fsS -H "X-aws-ec2-metadata-token: $TOKEN" http://169.254.169.254/latest/meta-data/placement/region)
export AWS_DEFAULT_REGION="$REGION"

log() { echo "$(date -u +%FT%TZ) [$(basename "$0")] $*"; }

param() { aws ssm get-parameter --name "/$PROJECT/$1" --query Parameter.Value --output text; }
secure_param() { aws ssm get-parameter --name "/$PROJECT/$1" --with-decryption --query Parameter.Value --output text; }

# Credenciales del usuario maestro de RDS (Secrets Manager, rotadas por AWS)
db_master() {
  aws secretsmanager get-secret-value --secret-id "$(param config/db_secret)" --query SecretString --output text
}

metric() { # metric <nombre> <valor> [unidad]
  aws cloudwatch put-metric-data --namespace InvenTrack --metric-name "$1" --value "$2" --unit "${3:-None}"
}
