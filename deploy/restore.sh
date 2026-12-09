#!/bin/bash
# Prueba de restauracion: restaura un respaldo de S3 en una base temporal, cuenta filas y la borra.
# Uso: restore.sh [s3://.../archivo.dump]   (sin argumento usa el respaldo mas reciente)
# Un respaldo que nunca se probo restaurar no es un respaldo.
source /opt/inventrack/lib.sh

BUCKET=$(param config/bucket)
DB_HOST=$(param config/db_host)
CRED=$(db_master)
export PGUSER=$(echo "$CRED" | jq -r .username)
export PGPASSWORD=$(echo "$CRED" | jq -r .password)
export PGSSLMODE=verify-full PGSSLROOTCERT="$APP_DIR/rds-ca.pem"

ORIGEN="${1:-}"
if [ -z "$ORIGEN" ]; then
  ULTIMO=$(aws s3 ls "s3://$BUCKET/backups/diarios/" | sort | tail -1 | awk '{print $4}')
  [ -n "$ULTIMO" ] || { log "No hay respaldos"; exit 1; }
  ORIGEN="s3://$BUCKET/backups/diarios/$ULTIMO"
fi

TEMP_DB="restore_prueba_$(date +%s)"
ARCHIVO=$(mktemp)
trap 'rm -f "$ARCHIVO"; psql -h "$DB_HOST" -d postgres -qc "DROP DATABASE IF EXISTS $TEMP_DB" || true' EXIT

log "Descargando $ORIGEN"
aws s3 cp "$ORIGEN" "$ARCHIVO" --only-show-errors
psql -h "$DB_HOST" -d postgres -qc "CREATE DATABASE $TEMP_DB"
pg_restore -h "$DB_HOST" -d "$TEMP_DB" --no-owner --exit-on-error "$ARCHIVO"

log "Conteo de filas en la copia restaurada:"
psql -h "$DB_HOST" -d "$TEMP_DB" -c "
  SELECT 'productos' AS tabla, count(*) FROM productos
  UNION ALL SELECT 'categorias', count(*) FROM categorias
  UNION ALL SELECT 'movimientos_inventario', count(*) FROM movimientos_inventario
  UNION ALL SELECT 'usuarios', count(*) FROM usuarios;"
log "Restauracion verificada; la base temporal $TEMP_DB se elimina"
