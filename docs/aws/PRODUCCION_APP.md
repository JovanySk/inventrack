# InvenTrack en produccion (AWS): imagen y variables de entorno

## Imagen Docker

```bash
docker build --build-arg APP_VERSION=$(git rev-parse --short HEAD) -t inventrack:local .
```

- Multi-etapa sobre `node:20.19-alpine`: `deps` (npm ci) -> `build` (npm run build) -> `prod-deps` (npm ci --omit=dev) -> `runtime`.
- La imagen final solo trae `dist/` (servidor + estaticos; `public/` ya se copia a `dist/client` en el build), `node_modules` de produccion, `package.json` y `db/` (SQL para inicializar RDS).
- Corre como usuario `node` (no root), escucha en `0.0.0.0:3000`. Caddy publica el HTTPS; el contenedor no necesita exponer puertos al host.
- `HEALTHCHECK` cada 30 s contra `http://127.0.0.1:3000/api/health` usando `fetch` de Node (sin curl). La misma ruta la consulta la Lambda cada 5 min, por lo que debe responder sin JWT.
- `/api/health` responde solo `{ status, db, requestId }` (200 si la base responde, 503 si no). No publica la version ni el uptime. El `select 1` se cachea 10 s y las peticiones simultaneas comparten la misma consulta, asi que llamarla en bucle no satura el pool de conexiones.
- Los logs salen por stdout en JSON (pino) y el driver `awslogs` los envia a CloudWatch Logs.

## Variables de entorno

| Variable | Para que sirve | Secreta | Valor en produccion |
|---|---|---|---|
| `DATABASE_URL` | Cadena de conexion a PostgreSQL (RDS 16). | Si (incluye contrasena) | `postgres://usuario:pass@<endpoint-rds>:5432/inventario_db` |
| `DB_SSL_CA_FILE` | **Recomendada en RDS.** Ruta al bundle de certificados de RDS: cifra la conexion y verifica el certificado del servidor (`rejectUnauthorized=true`). Tiene prioridad sobre `DB_SSL`. | No | p. ej. `/certs/rds-ca.pem` (montado como volumen de solo lectura) |
| `DB_SSL` | Solo si no se puede montar el bundle. `require` (o `true`/`1`) cifra la conexion pero **no** valida el certificado (`rejectUnauthorized=false`). `false`/`0`/`disable` o sin definir: sin TLS. Cualquier otro valor hace fallar el arranque. | No | Sin definir si se usa `DB_SSL_CA_FILE`; sin definir en local |
| `DB_POOL_MAX` | Maximo de conexiones del pool de postgres.js. | No | `10` (por defecto) |
| `JWT_SECRET` | Firma y verificacion de los JWT de sesion. | Si | Cadena aleatoria larga (32+ bytes) |
| `EMAIL_MODE` | Canal de correo: `log` (solo registra), `resend` o `ses`. | No | `ses` |
| `RESEND_API_KEY` | Llave de Resend; solo con `EMAIL_MODE=resend`. | Si | Sin definir al usar SES |
| `SENDER_EMAIL` | Remitente de los correos (debe estar verificado en SES). | No | `alertas@<dominio>` |
| `SENDER_NAME` | Nombre visible del remitente. | No | `InvenTrack` |
| `ALERT_EMAIL` | Destinatario de las alertas de stock bajo. | No | Correo del administrador |
| `APP_URL` | URL publica, usada en enlaces de los correos (confirmacion, etc.). | No | `https://<dominio>` |
| `APP_VERSION` | Version desplegada; va en el campo `version` de cada linea de log (no se publica en `/api/health`). La fija el build con `--build-arg`. | No | SHA corto del commit |
| `TRUST_PROXY` | Confiar en `X-Forwarded-For`/`X-Forwarded-Proto` de Caddy para IP real y esquema HTTPS. | No | `true` (solo detras de Caddy) |
| `LOG_LEVEL` | Nivel de pino (`debug`, `info`, `warn`, `error`). | No | `info` |
| `AWS_REGION` | Region de SES. Las credenciales salen del rol IAM de la instancia (sin llaves). | No | p. ej. `us-east-1` |

Fijadas por la imagen (no hace falta definirlas): `NODE_ENV=production`, `HOST=0.0.0.0`, `PORT=3000`.

Notas:

- Las variables secretas (`DATABASE_URL`, `JWT_SECRET`, `RESEND_API_KEY`) no van en el repositorio ni en la imagen; se cargan en la instancia (por ejemplo desde SSM Parameter Store o Secrets Manager) al levantar docker compose.
- Con `EMAIL_MODE=ses` no se definen `AWS_ACCESS_KEY_ID` ni `AWS_SECRET_ACCESS_KEY`: el SDK toma las credenciales temporales del perfil de la instancia EC2 (IMDSv2). Si el contenedor corre en red bridge, el limite de saltos de IMDSv2 de la instancia debe ser 2.
- En desarrollo nada de esto es obligatorio: `docker-compose.yml` y `npm run dev` siguen funcionando con `.env.example`.

## Cuentas semilla de `db/init.sql` (pendiente antes del primer despliegue)

`db/init.sql` crea tres usuarios con contrasenas publicadas en el repositorio:
`admin@inventrack.com` / `admin123`, `empleado@inventrack.com` / `empleado123` y `demo@inventrack.com` / `demo123`.
La imagen incluye `db/` y el script de inicializacion de RDS carga ese archivo (y `demo-seed.sql`) tal cual,
asi que **sin un paso extra la base de produccion queda con un administrador de contrasena conocida**.

Mientras el script de despliegue no lo resuelva (separar los usuarios semilla en un seed solo de desarrollo,
o crear el admin con una contrasena aleatoria guardada en SSM SecureString), justo despues de inicializar la base
hay que ejecutar con el usuario maestro algo equivalente a:

```sql
-- Contrasena nueva para el admin (generarla aleatoria y guardarla en SSM, nunca en el repositorio)
UPDATE usuarios SET hash_contrasena = crypt(:'admin_pass', gen_salt('bf', 10))
 WHERE correo_electronico = 'admin@inventrack.com';
-- Las cuentas de ejemplo no deben poder entrar: el trigger de soft delete las deja con esta_activo=false
-- y el login rechaza usuarios inactivos
DELETE FROM usuarios WHERE correo_electronico IN ('empleado@inventrack.com', 'demo@inventrack.com');
```

`demo-seed.sql` (productos y movimientos de ejemplo) tampoco deberia cargarse en produccion salvo que se pida de forma explicita.
