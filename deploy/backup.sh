#!/bin/bash
# Respaldo logico de la base (pg_dump) comprimido y subido a S3.
# Con --solo-metrica solo publica cuantas horas lleva sin respaldo exitoso (lo usa la alarma).
source /opt/inventrack/lib.sh

MARCA="$STATE_DIR/ultimo_respaldo"
# Marca de instalacion: si aun no hay ningun respaldo, las horas se cuentan desde aqui.
# Asi la alarma (>26 h) no salta en falso al arrancar un servidor nuevo, pero si salta
# si pasan mas de 26 h desde la instalacion sin un solo respaldo exitoso.
INSTALADO="$STATE_DIR/instalado"

publicar_metrica() {
  local ref ahora
  mkdir -p "$STATE_DIR"
  ahora=$(date +%s)
  if [ -s "$MARCA" ] && ref=$(cat "$MARCA") && [[ "$ref" =~ ^[0-9]+$ ]]; then
    :
  else
    [ -f "$INSTALADO" ] || touch "$INSTALADO"
    ref=$(stat -c %Y "$INSTALADO")
  fi
  metric HorasDesdeUltimoRespaldo "$(( (ahora - ref) / 3600 ))" Count
}

if [ "${1:-}" = "--solo-metrica" ]; then publicar_metrica; exit 0; fi

BUCKET=$(param config/bucket)
DB_HOST=$(param config/db_host)
DB_NAME=$(param config/db_name)
CRED=$(db_master)
# Asignar y exportar por separado: `export X=$(...)` oculta el error de la sustitucion
PGUSER=$(echo "$CRED" | jq -er .username)
PGPASSWORD=$(echo "$CRED" | jq -er .password)
export PGUSER PGPASSWORD
export PGSSLMODE=verify-full PGSSLROOTCERT="$APP_DIR/rds-ca.pem"

ARCHIVO="/tmp/inventrack-$(date -u +%Y%m%dT%H%M%SZ).dump"
trap 'rm -f "$ARCHIVO"' EXIT

log "pg_dump de $DB_NAME"
pg_dump -h "$DB_HOST" -d "$DB_NAME" --format=custom --compress=6 --no-owner -f "$ARCHIVO"
TAM=$(stat -c %s "$ARCHIVO")
if [ "$TAM" -lt 1024 ]; then log "ERROR: respaldo sospechosamente pequeno ($TAM bytes)"; exit 1; fi

DESTINO="s3://$BUCKET/backups/diarios/$(basename "$ARCHIVO")"
aws s3 cp "$ARCHIVO" "$DESTINO" --only-show-errors
mkdir -p "$STATE_DIR"
date +%s > "$MARCA"
log "Respaldo OK: $DESTINO ($TAM bytes)"
publicar_metrica
