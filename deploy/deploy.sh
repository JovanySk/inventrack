#!/bin/bash
# Despliega una version de InvenTrack. Uso: deploy.sh <sha-de-git-de-40-caracteres>
# Pasos: sincroniza archivos, inicializa/migra la base (idempotente), levanta la version nueva y
# verifica su salud. Si no queda saludable en 2 minutos regresa sola a la anterior (rollback).
# La salida de este script llega al log publico de GitHub Actions: nunca imprimir secretos ni logs de la app.
source /opt/inventrack/lib.sh

NUEVA="${1:?Falta la etiqueta de la imagen}"
if ! [[ "$NUEVA" =~ ^[0-9a-f]{40}$ ]]; then
  log "ERROR: la etiqueta debe ser un SHA de git de 40 caracteres hexadecimales"
  exit 1
fi
ANTERIOR=$(param image_tag 2>/dev/null || echo ninguna)
[ -n "$ANTERIOR" ] && [ "$ANTERIOR" != "None" ] || ANTERIOR=ninguna
cd "$APP_DIR"

# Copia de la configuracion con la que corre la version actual: si la nueva falla, el rollback
# regresa tambien compose.yml y Caddyfile, no solo la imagen.
CONFIG_ANTERIOR="$STATE_DIR/config-anterior"
mkdir -p "$CONFIG_ANTERIOR"
for F in compose.yml Caddyfile; do
  if [ -f "$APP_DIR/$F" ]; then cp -p "$APP_DIR/$F" "$CONFIG_ANTERIOR/$F"; fi
done

# Los archivos de deploy/ solo los sube Terraform (terraform apply); el workflow verifica antes de
# llamar a este script que S3 coincide con el commit que se despliega.
log "Actualizando archivos de despliegue desde S3"
BUCKET=$(param config/bucket)
aws s3 sync "s3://$BUCKET/deploy/" "$APP_DIR/" --exclude "*.pem" --exclude ".env" --only-show-errors
chmod 750 "$APP_DIR"/*.sh

# Todos los parametros se leen aqui, fuera de los heredocs: dentro de `cat <<EOF` un fallo de una
# sustitucion no activa set -e y el archivo quedaria con valores vacios.
ECR=$(param config/ecr_repo)
DB_HOST=$(param config/db_host)
DB_NAME=$(param config/db_name)
APP_URL=$(param config/app_url)
ALERT_EMAIL=$(param config/alert_email)
DOMAIN=$(param config/domain)
APP_PASS=$(secure_param db_app_password)
JWT_SECRET=$(secure_param jwt_secret)

for VAR in BUCKET ECR DB_HOST DB_NAME APP_URL ALERT_EMAIL DOMAIN APP_PASS JWT_SECRET; do
  if [ -z "${!VAR}" ] || [ "${!VAR}" = "None" ]; then
    log "ERROR: el parametro $VAR esta vacio en SSM; se aborta el despliegue"
    exit 1
  fi
done
if [ ${#JWT_SECRET} -lt 32 ]; then
  log "ERROR: jwt_secret tiene menos de 32 caracteres; se aborta el despliegue"
  exit 1
fi

log "Login en ECR"
aws ecr get-login-password | docker login --username AWS --password-stdin "${ECR%%/*}" >/dev/null

# Archivo .env con secretos: solo lo puede leer root, nunca se guarda en git ni en la imagen.
# Solo usa variables ya leidas y validadas arriba (ninguna sustitucion de comandos).
escribir_env() {
  local tag="$1"
  (
    umask 077
    cat > "$APP_DIR/.env" <<EOF || exit 1
DATABASE_URL=postgres://inventrack_app:${APP_PASS}@${DB_HOST}:5432/${DB_NAME}
JWT_SECRET=${JWT_SECRET}
APP_URL=${APP_URL}
APP_VERSION=${tag}
EMAIL_MODE=ses
SENDER_EMAIL=${ALERT_EMAIL}
SENDER_NAME=InvenTrack
ALERT_EMAIL=${ALERT_EMAIL}
AWS_REGION=${REGION}
LOG_LEVEL=info
EOF
    cat > "$APP_DIR/.compose.env" <<EOF || exit 1
IMAGE=${ECR}:${tag}
DOMAIN=${DOMAIN}
ACME_EMAIL=${ALERT_EMAIL}
AWS_REGION=${REGION}
EOF
  )
}

# Se llama dentro de un `if`, donde set -e no aplica: cada paso comprueba su error a mano.
# `up -d` espera a que la app quede healthy (caddy depende de service_healthy) y no tiene limite
# propio: si la app se cae en bucle al arrancar (restart: unless-stopped la deja en "restarting" y
# compose sigue esperando), sin `timeout` el script nunca llegaria al rollback y SSM lo mataria a
# los 900 s con la version mala arriba. Con el limite, ese caso tambien lleva al rollback.
levantar() {
  escribir_env "$1" || return 1
  timeout 300 docker compose --env-file "$APP_DIR/.compose.env" pull --quiet || return 1
  timeout 150 docker compose --env-file "$APP_DIR/.compose.env" up -d --remove-orphans || return 1
}

saludable() {
  local estado
  for _ in $(seq 1 24); do
    estado=$(docker inspect --format '{{.State.Health.Status}}' inventrack-app-1 2>/dev/null || echo none)
    if [ "$estado" = "healthy" ]; then return 0; fi
    sleep 5
  done
  return 1
}

# Antes de tocar los contenedores: si la base falla, la version actual sigue corriendo intacta.
log "Inicializando y migrando la base (idempotente)"
/opt/inventrack/db-init.sh "$NUEVA"

# Credenciales temporales solo de SES para la app (el contenedor no tiene acceso a IMDS).
# Tambien instala el timer que las renueva cada 15 minutos. Si falla, no se toca nada.
/opt/inventrack/app-credenciales.sh --instalar

log "Desplegando $NUEVA (anterior: $ANTERIOR)"
if levantar "$NUEVA" && saludable; then
  aws ssm put-parameter --name "/$PROJECT/image_tag" --value "$NUEVA" --type String --overwrite >/dev/null
  log "OK: $NUEVA esta en produccion y saludable"
  docker image prune -f >/dev/null || true
  exit 0
fi

# No se imprimen logs de la app aqui: esta salida es publica (GitHub Actions).
log "ERROR: $NUEVA no paso el chequeo de salud. Revisar los logs en CloudWatch, grupo /inventrack/app"
if [ "$ANTERIOR" = "ninguna" ] || [ "$ANTERIOR" = "$NUEVA" ]; then
  log "ERROR: no hay una version anterior distinta a la cual regresar; no se hace rollback"
  exit 1
fi

log "Rollback a $ANTERIOR (imagen y configuracion anteriores)"
for F in compose.yml Caddyfile; do
  if [ -f "$CONFIG_ANTERIOR/$F" ]; then cp -p "$CONFIG_ANTERIOR/$F" "$APP_DIR/$F"; fi
done
if levantar "$ANTERIOR" && saludable; then
  log "Rollback completado: $ANTERIOR sigue en produccion (el despliegue de $NUEVA fallo)"
else
  log "ERROR: el rollback a $ANTERIOR tampoco quedo saludable; revisar a mano (CloudWatch /inventrack/app)"
fi
exit 1
