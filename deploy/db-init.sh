#!/bin/bash
# Inicializa la base de RDS y la mantiene al dia. Es idempotente (deploy.sh lo corre en cada despliegue):
# esquema y datos de demostracion solo si no existe la tabla productos, migraciones con IF NOT EXISTS,
# rol de la app creado si falta y luego ALTER, y contrasenas de admin/empleado con UPDATE.
# El usuario de la app tiene permisos minimos (solo leer y escribir datos; no puede borrar tablas ni crear usuarios).
# Uso: db-init.sh <etiqueta-de-imagen>   (los .sql vienen dentro de la imagen de la app)
source /opt/inventrack/lib.sh

TAG="${1:?Falta la etiqueta de la imagen}"
IMAGE="$(param config/ecr_repo):$TAG"
DB_HOST=$(param config/db_host)
DB_NAME=$(param config/db_name)
APP_PASS=$(secure_param db_app_password)
CRED=$(db_master)
# Asignar y exportar por separado: `export X=$(...)` oculta el error de la sustitucion
PGUSER=$(echo "$CRED" | jq -er .username)
PGPASSWORD=$(echo "$CRED" | jq -er .password)
export PGUSER PGPASSWORD
export PGSSLMODE=verify-full PGSSLROOTCERT="$APP_DIR/rds-ca.pem" PGHOST="$DB_HOST" PGDATABASE="$DB_NAME"

ECR=$(param config/ecr_repo)
aws ecr get-login-password | docker login --username AWS --password-stdin "${ECR%%/*}" >/dev/null
docker pull --quiet "$IMAGE" >/dev/null

YA_EXISTE=$(psql -tAc "SELECT to_regclass('public.productos') IS NOT NULL")
if [ "$YA_EXISTE" = "t" ]; then
  log "El esquema ya existe: no se vuelve a cargar"
else
  log "Creando esquema"
  docker run --rm --entrypoint cat "$IMAGE" /app/db/init.sql | psql -v ON_ERROR_STOP=1 -q
  log "Cargando datos de demostracion"
  docker run --rm --entrypoint cat "$IMAGE" /app/db/demo-seed.sql | psql -v ON_ERROR_STOP=1 -q
fi

log "Aplicando migraciones (todas son idempotentes)"
# Se captura en una variable con comprobacion: en `for M in $(...)` un fallo pasaria en silencio
if ! MIGRACIONES=$(docker run --rm --entrypoint sh "$IMAGE" -c 'ls -1 /app/db/migrations/*.sql'); then
  log "ERROR: no se pudo listar las migraciones dentro de la imagen $TAG"
  exit 1
fi
MIGRACIONES=$(printf '%s\n' "$MIGRACIONES" | sort)
for M in $MIGRACIONES; do
  log "  $M"
  docker run --rm --entrypoint cat "$IMAGE" "$M" | psql -v ON_ERROR_STOP=1 -q
done

log "Contrasenas de produccion para admin y empleado (las de init.sql solo sirven en local)"
ADMIN_PASS=$(secure_param cuentas/admin_password)
EMPLEADO_PASS=$(secure_param cuentas/empleado_password)
for VAR in APP_PASS ADMIN_PASS EMPLEADO_PASS; do
  if [ -z "${!VAR}" ] || [ "${!VAR}" = "None" ]; then log "ERROR: el parametro $VAR esta vacio en SSM"; exit 1; fi
done
export ADMIN_PASS EMPLEADO_PASS
psql -v ON_ERROR_STOP=1 -q <<'SQL'
\getenv admin_pass ADMIN_PASS
\getenv empleado_pass EMPLEADO_PASS
UPDATE usuarios SET hash_contrasena = crypt(:'admin_pass', gen_salt('bf', 10)) WHERE correo_electronico = 'admin@inventrack.com';
UPDATE usuarios SET hash_contrasena = crypt(:'empleado_pass', gen_salt('bf', 10)) WHERE correo_electronico = 'empleado@inventrack.com';
SQL

log "Usuario de la aplicacion con permisos minimos"
export APP_PASS
psql -v ON_ERROR_STOP=1 -q -v db_name="$DB_NAME" <<'SQL'
\getenv app_pass APP_PASS
SELECT format('CREATE ROLE inventrack_app LOGIN PASSWORD %L', :'app_pass')
WHERE NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'inventrack_app') \gexec
ALTER ROLE inventrack_app WITH LOGIN PASSWORD :'app_pass' NOSUPERUSER NOCREATEDB NOCREATEROLE CONNECTION LIMIT 20;
GRANT CONNECT ON DATABASE :"db_name" TO inventrack_app;
GRANT USAGE ON SCHEMA public TO inventrack_app;
GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA public TO inventrack_app;
GRANT USAGE, SELECT, UPDATE ON ALL SEQUENCES IN SCHEMA public TO inventrack_app;
GRANT EXECUTE ON ALL FUNCTIONS IN SCHEMA public TO inventrack_app;
ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO inventrack_app;
ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT USAGE, SELECT, UPDATE ON SEQUENCES TO inventrack_app;
SQL

psql -tAc "SELECT 'productos: ' || count(*) FROM productos"
log "Base inicializada"
