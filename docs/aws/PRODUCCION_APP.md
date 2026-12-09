# InvenTrack en producción (AWS): imagen, variables de entorno y cuentas

Este documento describe cómo se empaqueta la app y con qué configuración corre en el servidor. La infraestructura está en [ARQUITECTURA.md](ARQUITECTURA.md) y la operación en el [RUNBOOK](RUNBOOK.md).

## Imagen Docker

```bash
docker build --provenance=false --build-arg APP_VERSION=$(git rev-parse HEAD) -t inventrack:local .
```

- Multietapa sobre `node:22-alpine` (la etapa `runtime` corre `apk upgrade --no-cache` para traer los parches de Alpine): `deps` (`npm ci`) → `build` (`npm run build`) → `prod-deps` (`npm ci --omit=dev`) → `runtime`.
- La imagen final solo trae `dist/` (servidor y estáticos; `public/` se copia a `dist/client` en el build), los `node_modules` de producción, `package.json` y `db/` (SQL para inicializar RDS). No incluye el código fuente ni las dependencias de desarrollo.
- Corre como usuario `node` (no root) y escucha en `0.0.0.0:3000`. Caddy publica el HTTPS; el contenedor no expone puertos al host.
- `HEALTHCHECK` cada 30 s contra `http://127.0.0.1:3000/api/health`, con el `fetch` de Node (sin curl). La misma ruta la consulta la Lambda cada 5 minutos, así que responde sin JWT.
- `/api/health` responde solo `{ status, db, requestId }`: 200 si la base responde y 503 si no. No publica la versión ni el uptime. El `select 1` se cachea 10 s y las peticiones simultáneas comparten la consulta, así que llamarla en bucle no satura el pool.
- Los logs salen por stdout en JSON (pino) y el driver `awslogs` los envía a CloudWatch Logs (`/inventrack/app`).
- En CI la etiqueta es el SHA completo del commit (40 caracteres) y ECR la guarda como inmutable.
- `--provenance=false` evita que Docker Desktop suba la imagen como índice OCI con atestación: así cada versión ocupa una sola entrada en ECR y la regla de retención cuenta versiones, no piezas. El workflow de GitHub no lo usa: la versión actual (`f29edec`) se subió como índice OCI, ocupa tres entradas y su escaneo está en el manifiesto de la plataforma (ver el [RUNBOOK](RUNBOOK.md#vulnerabilidades-en-la-imagen)).

## Cómo corre en el servidor

[`deploy/compose.yml`](../../deploy/compose.yml) levanta dos servicios en la red `interna` (`172.30.0.0/24`):

| Servicio | Imagen | Endurecimiento |
|---|---|---|
| `app` | `<ecr>/inventrack:<sha>` | `read_only`, `tmpfs /tmp`, `no-new-privileges`, `cap_drop: ALL`, 512 MB, healthcheck, logs a `/inventrack/app` |
| `caddy` | `caddy:2.8.4-alpine` | `read_only` (escribe solo en sus volúmenes), `cap_drop: ALL` + `NET_BIND_SERVICE`, 200 procesos, 128 MB, arranca cuando la app está `healthy` |

Montajes de la app: el bundle de certificados de RDS (`/certs/rds-ca.pem`) y `/var/lib/inventrack/app-aws` en `/aws`, ambos de solo lectura.

## Variables de entorno

`deploy.sh` escribe `/opt/inventrack/.env` en cada despliegue (con `umask 077`, solo root) a partir de SSM Parameter Store, y valida que ningún valor esté vacío y que `JWT_SECRET` tenga al menos 32 caracteres. `compose.yml` agrega las variables fijas.

| Variable | Para qué sirve | Secreta | Valor en producción | Origen |
|---|---|---|---|---|
| `DATABASE_URL` | Conexión a PostgreSQL con el usuario de permisos mínimos | Sí | `postgres://inventrack_app:<pass>@<endpoint-rds>:5432/inventario_db` | `/inventrack/db_app_password` + `config/db_host` + `config/db_name` |
| `DB_SSL_CA_FILE` | Cifra la conexión y verifica el certificado de RDS (`rejectUnauthorized=true`). Tiene prioridad sobre `DB_SSL`. | No | `/certs/rds-ca.pem` | `compose.yml` |
| `DB_SSL` | Solo si no se puede montar el bundle: `require` cifra pero **no** valida el certificado. Cualquier valor no reconocido hace fallar el arranque. | No | Sin definir | — |
| `DB_POOL_MAX` | Máximo de conexiones del pool de postgres.js | No | `10` (por defecto) | — |
| `JWT_SECRET` | Firma y verificación de los JWT de sesión. En producción falla en cerrado si falta, si es corta o si es la clave de desarrollo. | Sí | 64 caracteres aleatorios | `/inventrack/jwt_secret` |
| `APP_URL` | URL pública, usada en los enlaces de los correos | No | `https://inventrack.<ip>.sslip.io` | `config/app_url` |
| `APP_VERSION` | Versión desplegada; aparece en el campo `version` de cada log (no en `/api/health`) | No | SHA del commit | `deploy.sh` |
| `EMAIL_MODE` | Canal de correo: `log`, `resend` o `ses` | No | `ses` | `deploy.sh` |
| `SENDER_EMAIL` / `SENDER_NAME` | Remitente (identidad verificada en SES) | No | correo de alertas / `InvenTrack` | `config/alert_email` |
| `ALERT_EMAIL` | Destinatario de las alertas de stock bajo | No | correo de alertas | `config/alert_email` |
| `AWS_REGION` | Región de SES | No | `us-east-2` | región de la instancia |
| `AWS_CONFIG_FILE` | Perfil con `credential_process = cat /aws/ses.json` (credenciales temporales solo de SES) | No | `/aws/config` | `compose.yml` |
| `AWS_EC2_METADATA_DISABLED` | El SDK no intenta usar IMDS | No | `true` | `compose.yml` |
| `TRUST_PROXY` | Confiar en `X-Forwarded-For` y `X-Forwarded-Proto` de Caddy para la IP real | No | `true` | `compose.yml` |
| `LOG_LEVEL` | Nivel de pino | No | `info` | `deploy.sh` |
| `RESEND_API_KEY` | Llave de Resend; solo con `EMAIL_MODE=resend` | Sí | Sin definir | — |

Fijadas por la imagen: `NODE_ENV=production`, `HOST=0.0.0.0` y `PORT=3000`.

### Credenciales de AWS de la app

- La app **no** usa el rol de la instancia. La instancia tiene `http_put_response_hop_limit = 1` y la guardia de iptables `inventrack-imds-guard` rechaza el tráfico de los contenedores hacia 169.254.169.254, así que ningún contenedor puede leer las credenciales del rol del servidor.
- En el host, [`deploy/app-credenciales.sh`](../../deploy/app-credenciales.sh) asume el rol `inventrack-app-correo` (parámetro `/inventrack/config/app_correo_role`) cada 15 minutos con un timer de systemd y escribe `ses.json` (formato de `credential_process`, duración de 1 hora, dueño `root:1000`, permisos 640). El SDK vuelve a leer el archivo cuando vencen.
- El único permiso de ese rol es `ses:SendEmail` y `ses:SendRawEmail` con la condición `ses:FromAddress` igual al remitente configurado.
- No se definen `AWS_ACCESS_KEY_ID` ni `AWS_SECRET_ACCESS_KEY` en ningún lado.

## Cuentas en producción

| Cuenta | Contraseña en producción | Quién la conoce |
|---|---|---|
| `demo@inventrack.com` (rol `demo`, solo lectura) | `demo123`, **pública a propósito** | Cualquiera: es la cuenta de la demo |
| `admin@inventrack.com` | Aleatoria de 20 caracteres, en `/inventrack/cuentas/admin_password` (SecureString) | Solo el operador, por SSM |
| `empleado@inventrack.com` | Aleatoria de 20 caracteres, en `/inventrack/cuentas/empleado_password` (SecureString) | Solo el operador, por SSM |

[`db/init.sql`](../../db/init.sql) crea las tres cuentas con contraseñas de desarrollo (`admin123`, `empleado123`, `demo123`). En producción, [`deploy/db-init.sh`](../../deploy/db-init.sh) reemplaza en **cada despliegue** las contraseñas de admin y empleado por las de SSM, así que las de desarrollo nunca sirven en producción (verificado el 9 de diciembre de 2026: `admin@inventrack.com` con `admin123` es rechazado y redirige a `/login?e=credentials`). El botón de acceso rápido de Administrador del login no aparece en producción (solo con `npm run dev` o `SHOW_ADMIN_DEMO=true`).

`db-init.sh` carga `init.sql` y `demo-seed.sql` **solo si la base está vacía** (no existe la tabla `productos`). El catálogo de demostración (52 productos, 7 pasillos y unos 1,000 movimientos) se carga en producción a propósito, porque el sitio es una demo pública. En los despliegues siguientes solo se aplican las migraciones de `db/migrations/`, que son idempotentes.

Para leer una contraseña de producción (solo el operador):

```bash
aws ssm get-parameter --name /inventrack/cuentas/admin_password --with-decryption \
  --query Parameter.Value --output text --region us-east-2
```

## Desarrollo local

Nada de esto es obligatorio en local: `npm run dev` con un `.env` mínimo y `docker-compose.yml` siguen funcionando (ver el [README](../../README.md#desarrollo-local)). `docker-compose.prod.yml` es un archivo antiguo que ya no se usa; la producción usa `deploy/compose.yml`.
