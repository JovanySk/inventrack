# Seguridad de InvenTrack

Este documento describe contra qué se protege InvenTrack en producción, con qué controles concretos (y en qué archivo están) y qué límites tiene hoy. Todo lo que aparece aquí está implementado en este repositorio o se verificó contra el entorno real en AWS el 9 de diciembre de 2026.

**Contexto.** InvenTrack es un proyecto personal y académico desplegado como servicio de producción en https://inventrack.3.130.221.112.sslip.io. Expone a internet una cuenta demo pública de solo lectura. Las cuentas de administrador y empleado de producción tienen contraseñas aleatorias de 20 caracteres que genera Terraform y guarda SSM Parameter Store ([`infra/database.tf`](../infra/database.tf)); [`deploy/db-init.sh`](../deploy/db-init.sh) las aplica en cada despliegue.

## Activos que se protegen

| Activo | Dónde vive |
|---|---|
| Datos del inventario y usuarios (hashes bcrypt) | RDS PostgreSQL en subredes privadas |
| Clave de firma de sesiones (`JWT_SECRET`) | SSM Parameter Store (SecureString) → `.env` del servidor (600) |
| Contraseña maestra de RDS | Secrets Manager (la administra RDS) |
| Contraseña del usuario de BD de la app y de las cuentas admin y empleado | SSM Parameter Store (SecureString) |
| Credenciales del rol del servidor | IMDSv2 de la instancia (solo el host) |
| Capacidad de desplegar | Rol `inventrack-github-deploy` (OIDC) y documento SSM `inventrack-desplegar` |
| Respaldos | S3 privado, cifrado y versionado |
| Estado de Terraform (incluye los valores de `random_password`) | Bucket S3 `inventrack-tfstate-*`, privado, cifrado y versionado |

## Modelo de amenazas

### 1. Bots y fuerza bruta contra el login

| Control | Archivo |
|---|---|
| Freno de intentos fallidos por IP+correo (5 en 15 min) y por IP sumando todos los correos (20 en 15 min). Quien falla solo se bloquea a sí mismo, así que nadie puede dejar inutilizable la cuenta demo o la de un administrador. | [`src/lib/loginThrottle.ts`](../src/lib/loginThrottle.ts), [`src/pages/login.astro`](../src/pages/login.astro) |
| Siempre se compara con bcrypt; si el correo no existe se usa un hash ficticio, para que el tiempo de respuesta no revele qué cuentas existen. | [`src/pages/login.astro`](../src/pages/login.astro), `DUMMY_HASH` en `loginThrottle.ts` |
| Límite general de 150 peticiones por IP cada 15 minutos (429 con `Retry-After`). | [`src/middleware.ts`](../src/middleware.ts) |
| El registro, que envía correos, admite 5 intentos por IP y 3 por correo cada hora. | [`src/pages/api/auth/register.ts`](../src/pages/api/auth/register.ts), [`src/lib/rateLimit.ts`](../src/lib/rateLimit.ts) |
| La IP real se toma de `X-Forwarded-For` solo cuando `TRUST_PROXY=true` (detrás de Caddy), y se descartan valores anómalos. | [`src/lib/http.ts`](../src/lib/http.ts), [`deploy/compose.yml`](../deploy/compose.yml) |
| Las contraseñas de producción de admin y empleado son aleatorias; `admin123` y `empleado123` solo existen en local (verificado el 9 de diciembre de 2026: `admin@inventrack.com` con `admin123` es rechazado en producción y redirige a `/login?e=credentials`). El botón de acceso rápido de Administrador no aparece en producción. | [`infra/database.tf`](../infra/database.tf), [`deploy/db-init.sh`](../deploy/db-init.sh), `login.astro` |

### 2. Inyección SQL y XSS

| Control | Archivo |
|---|---|
| Todas las consultas pasan por Drizzle ORM; las plantillas `sql` parametrizan los valores. No hay SQL construido con concatenación de texto. | [`src/db/`](../src/db/), [`src/pages/api/`](../src/pages/api/) |
| Validación de entrada (longitudes, rangos y formato de correo) y restricciones `CHECK` en la base (precio y existencia no negativos, formato de correo). | [`src/lib/validation.ts`](../src/lib/validation.ts), [`db/init.sql`](../db/init.sql) |
| Astro escapa las expresiones de las plantillas. El HTML que se arma en el navegador escapa cada dato con `esc()`, y el correo de alertas con `escHtml()`. | [`src/lib/ui.ts`](../src/lib/ui.ts), [`src/lib/email.ts`](../src/lib/email.ts) |
| Content-Security-Policy desde Caddy: `default-src 'self'`, `object-src 'none'`, `frame-ancestors 'none'`, `base-uri 'self'`, `form-action 'self'` y `connect-src 'self'`. Con `defer`, Caddy reemplaza la CSP que pone la app. | [`deploy/Caddyfile`](../deploy/Caddyfile) |
| No se suben archivos de imagen: la foto de un producto se elige de un catálogo fijo y se valida en el servidor. | `isValidProductImage` en [`src/lib/catalog.ts`](../src/lib/catalog.ts) |
| La importación XML acepta como máximo 2 MB (y Caddy, 3 MB para la petición multipart) y requiere el permiso `product:create`. | [`src/pages/api/xml/index.ts`](../src/pages/api/xml/index.ts), `Caddyfile` |

### 3. Robo de credenciales y secretos

| Control | Archivo |
|---|---|
| La sesión es un JWT en una cookie `httpOnly`, `SameSite=Lax` y `Secure`, con vencimiento de 8 horas. | [`src/pages/login.astro`](../src/pages/login.astro) |
| `JWT_SECRET` falla en cerrado: en producción, si falta, mide menos de 32 caracteres o es la clave de desarrollo, la app responde 500 en vez de aceptar tokens. | [`src/lib/jwtSecret.ts`](../src/lib/jwtSecret.ts) |
| Ningún secreto vive en git, en la imagen ni en Terraform en texto plano. `deploy.sh` genera `.env` con `umask 077` en cada despliegue y valida que ningún valor esté vacío. | [`deploy/deploy.sh`](../deploy/deploy.sh) |
| Solo IMDSv2, con `http_put_response_hop_limit = 1`: la respuesta del token no cruza la red de Docker. Además, una regla de iptables en `DOCKER-USER` rechaza el tráfico de cualquier contenedor hacia 169.254.169.254 (servicio `inventrack-imds-guard`). | [`infra/compute.tf`](../infra/compute.tf), [`deploy/host-hardening.sh`](../deploy/host-hardening.sh) |
| La app no usa el rol de la instancia. El host asume cada 15 minutos el rol `inventrack-app-correo`, cuyo único permiso es `ses:SendEmail` y `ses:SendRawEmail` desde el remitente configurado, y deja credenciales de 1 hora en un archivo de solo lectura para el contenedor. | [`deploy/app-credenciales.sh`](../deploy/app-credenciales.sh), `compute.tf`, `compose.yml` |
| Sin SSH ni puerto 22: la administración es por SSM Session Manager y queda en CloudTrail. | [`infra/network.tf`](../infra/network.tf), `compute.tf` |
| GitHub Actions no guarda llaves de AWS: usa OIDC. La política de confianza exige `aud = sts.amazonaws.com` y el `sub` inmutable del repositorio en el ambiente `produccion` (`repo:JovanySk@<id>/inventrack@<id>:environment:produccion`), y el ambiente solo admite despliegues desde `main`; las sesiones duran 1 hora como máximo. Primer despliegue correcto: ejecución [48289963467](https://github.com/JovanySk/inventrack/actions/runs/48289963467) del 9 de diciembre de 2026. | [`infra/cicd.tf`](../infra/cicd.tf), [`.github/workflows/deploy.yml`](../.github/workflows/deploy.yml) |
| La salida de los despliegues va a CloudWatch (`/inventrack/despliegues`); el log público del workflow solo muestra las líneas de `log()`, que nunca imprimen secretos. | `deploy.yml`, `deploy.sh` |
| La conexión a RDS usa TLS con verificación del certificado (`DB_SSL_CA_FILE` con el bundle de RDS) y RDS rechaza conexiones sin SSL (`rds.force_ssl=1`). | [`src/db/ssl.ts`](../src/db/ssl.ts), [`infra/database.tf`](../infra/database.tf) |

### 4. Escalada de privilegios

| Control | Archivo |
|---|---|
| Tabla explícita de permisos por prefijo de ruta y método. Un método que escribe sobre una ruta que no está en la tabla se rechaza por defecto. Las rutas se comparan por segmentos, decodificadas y en minúsculas, así que `/api//products` o `/api/%70roducts` no esquivan la tabla. | [`src/lib/permissions.ts`](../src/lib/permissions.ts) (30 pruebas en `permissions.test.ts`) |
| Páginas con permiso propio (`/usuarios` exige `user:read` o `user:manage`). La cuenta demo que intenta entrar a `/usuarios` es redirigida a `/` (verificado en producción). | `permissions.ts`, [`src/middleware.ts`](../src/middleware.ts) |
| Solo se saltan el middleware `/_astro/` y los archivos con extensión estática conocida fuera de `/api/`. | `isStaticAssetPath` en `permissions.ts` |
| El rol `demo` solo tiene `product:read` y `movement:read`. Las alertas por correo exigen `product:update`. | [`db/init.sql`](../db/init.sql), `permissions.ts` |
| El usuario de BD de la app (`inventrack_app`) solo puede leer y escribir datos: sin `CREATEDB` ni `CREATEROLE`, sin DDL y con un máximo de 20 conexiones. | [`deploy/db-init.sh`](../deploy/db-init.sh) |
| Contenedores con sistema de archivos de solo lectura, usuario sin privilegios (`node`), `cap_drop: ALL`, `no-new-privileges` y límites de memoria. | [`deploy/compose.yml`](../deploy/compose.yml), [`Dockerfile`](../Dockerfile) |
| El único comando que GitHub puede ejecutar en el servidor es `deploy.sh` con un SHA que cumpla `^[0-9a-f]{40}$` (documento SSM propio). Los scripts de `deploy/` solo los sube Terraform, y el workflow se detiene si S3 no coincide con el commit. | `infra/cicd.tf`, [`infra/storage.tf`](../infra/storage.tf), `deploy.yml` |
| Permisos de IAM acotados por rol. La política propia del servidor solo permite descargar de su repositorio de ECR, leer `deploy/*` y leer y escribir `backups/*` en su bucket, leer los parámetros `/inventrack/*`, actualizar `/inventrack/image_tag`, leer el secreto maestro de RDS, escribir en el grupo `/inventrack/despliegues`, publicar métricas y asumir el rol de correo. **Además** lleva las políticas administradas `AmazonSSMManagedInstanceCore` y `CloudWatchAgentServerPolicy`, que permiten, entre otras cosas, leer cualquier parámetro de SSM de la cuenta (ver el límite 13). La Lambda solo publica métricas en el espacio `InvenTrack`. | `compute.tf`, [`infra/uptime.tf`](../infra/uptime.tf) |

### 5. Cadena de suministro

| Control | Archivo |
|---|---|
| Las acciones de GitHub están fijadas a un SHA de commit, con el tag en un comentario. | `deploy.yml` |
| `npm ci` con `package-lock.json` en el build y en CI. | `Dockerfile`, `deploy.yml` |
| Versiones fijas: `node:22-alpine` (rama mayor; la etapa `runtime` aplica `apk upgrade --no-cache` en cada build), `caddy:2.8.4-alpine` y docker compose v2.29.7, cuyo binario se verifica con SHA-256 contra un hash fijo en el código. | `Dockerfile`, `compose.yml`, `host-hardening.sh`, [`infra/templates/bootstrap.sh.tftpl`](../infra/templates/bootstrap.sh.tftpl) |
| ECR con tags inmutables (cada imagen es un SHA de git) y escaneo de vulnerabilidades al subir. La imagen en producción (`f29edec`) tiene 0 hallazgos en el escaneo básico (9 de diciembre de 2026). | [`infra/storage.tf`](../infra/storage.tf) |
| Parches de seguridad diarios del sistema operativo con `dnf-automatic`, con el repositorio apuntando a `latest`. | `host-hardening.sh`, `bootstrap.sh.tftpl` |
| La imagen final no incluye el código fuente ni las dependencias de desarrollo. | `Dockerfile` |

### 6. Phishing y abuso del correo

| Control | Archivo |
|---|---|
| La identidad de SES está verificada y el rol de la app solo puede enviar con `ses:FromAddress` igual al remitente configurado. | [`infra/monitoring.tf`](../infra/monitoring.tf), [`infra/compute.tf`](../infra/compute.tf) |
| El nombre del remitente se limpia de comillas, `<`, `>` y saltos de línea (evita la inyección de cabeceras). | `formatSender` en [`src/lib/email.ts`](../src/lib/email.ts) |
| Enviar la alerta exige `product:update`: la cuenta demo no puede disparar correos. El registro tiene su propio límite por IP y por correo. | `permissions.ts`, `register.ts` |
| La cuenta demo ve el destinatario de las alertas enmascarado. | `canSeeAlertRecipient` en `permissions.ts`, `maskEmail` en `email.ts` |

### 7. Exposición de datos

| Control | Archivo |
|---|---|
| RDS no es pública (`publicly_accessible = false`), está en subredes sin ruta a internet y solo acepta el puerto 5432 desde el grupo de seguridad web. | [`infra/database.tf`](../infra/database.tf), [`infra/network.tf`](../infra/network.tf) |
| Cifrado en reposo: RDS, discos EBS (también por defecto en toda la cuenta), S3 (AES-256) y ECR. | `database.tf`, `compute.tf`, `security.tf`, `storage.tf` |
| Buckets privados, con bloqueo de acceso público en toda la cuenta y políticas que rechazan cualquier acceso sin TLS. | `storage.tf`, [`infra/security.tf`](../infra/security.tf) |
| `/api/health` solo responde `status`, `db` y `requestId`; no publica la versión ni el uptime. | [`src/pages/api/health.ts`](../src/pages/api/health.ts) |
| Los errores 500 no muestran el mensaje interno: devuelven un `requestId` para buscar el detalle en CloudWatch. | `serverError` en [`src/lib/http.ts`](../src/lib/http.ts) |
| Los logs de acceso de la app no incluyen cookies, tokens ni cuerpos, y Caddy redacta las cookies por defecto. Excepción: Caddy registra la URI completa, con la cadena de consulta, así que el token del enlace de confirmación de registro (`/api/auth/confirm?token=…`, válido 24 horas) queda en `/inventrack/caddy` (ver el límite 14). Caddy quita las cabeceras `Server` y `X-Powered-By`. | `middleware.ts`, `Caddyfile`, [`src/lib/email.ts`](../src/lib/email.ts) |
| Cabeceras verificadas en producción con `curl -D - /login`: `Strict-Transport-Security: max-age=31536000; includeSubDomains`, `X-Frame-Options: DENY`, `X-Content-Type-Options: nosniff`, `Referrer-Policy: strict-origin-when-cross-origin`, `Permissions-Policy: camera=(), microphone=(), geolocation=(), payment=(), usb=()`, `Cross-Origin-Opener-Policy: same-origin` y la CSP descrita arriba. | `Caddyfile` |

### 8. Denegación de servicio básica

| Control | Archivo |
|---|---|
| Límite de peticiones por IP en la app y límites de tamaño del cuerpo en Caddy (2 MB en general, 3 MB para XML). | `middleware.ts`, `Caddyfile` |
| `/api/health` es público, pero cachea el `select 1` 10 segundos y comparte la consulta en curso, así que llamarlo en bucle no satura la base. | [`src/lib/healthCache.ts`](../src/lib/healthCache.ts) |
| Límites de recursos: app 512 MB, Caddy 128 MB y 200 procesos, pool de 10 conexiones a la BD y 20 conexiones como máximo para el usuario de la app. | `compose.yml`, [`src/db/index.ts`](../src/db/index.ts), `db-init.sh` |
| Autorrecuperación: las alarmas de status check recuperan o reinician la instancia, y los contenedores se reinician solos si terminan por sí mismos (no si se detienen a mano; ver el límite 12). | [`infra/monitoring.tf`](../infra/monitoring.tf) |
| AWS Shield Standard viene incluido sin costo en todas las cuentas de AWS y cubre ataques comunes de red y transporte. | (servicio de AWS) |

## Detección y respuesta

- **GuardDuty** está habilitado (fuentes básicas e inicios de sesión de RDS). Los hallazgos de severidad 4 o mayor llegan por EventBridge al tema SNS de alarmas, es decir, al correo del operador. Las protecciones de pago adicionales (malware en EBS, eventos de datos de S3, runtime, EKS, Lambda) están apagadas. Ver [`infra/security.tf`](../infra/security.tf) y el procedimiento en el [RUNBOOK](aws/RUNBOOK.md#hallazgos-de-guardduty).
- **CloudTrail** `inventrack-auditoria`: multirregión, incluye servicios globales y valida la integridad de los archivos de log. Se guarda 365 días en un bucket versionado al que solo puede escribir ese trail.
- **IAM Access Analyzer** avisa si algún recurso queda compartido fuera de la cuenta.
- **Política de contraseñas IAM**: 14 caracteres como mínimo, complejidad y sin reutilizar las últimas 12.
- **Alarmas de CloudWatch** de errores de la app, sitio caído y uso de recursos (ver [ARQUITECTURA](aws/ARQUITECTURA.md#alarmas)).

## Límites conocidos

Estos límites se aceptan a conciencia en esta etapa y están documentados para que nadie los descubra por sorpresa:

1. **CSP con `'unsafe-inline'` en `script-src` y `style-src`.** Astro incrusta scripts en línea (islas y `<script is:inline>` del login). Mientras siga así, la CSP no frena un script inyectado; la defensa principal contra XSS es el escape de salida. Para quitarlo hay que convertir los scripts en línea en archivos y poner `vite.build.assetsInlineLimit = 0` (anotado en el `Caddyfile`).
2. **El rate limit vive en memoria y por proceso.** Se reinicia con cada despliegue o reinicio del contenedor, y con varias réplicas cada una llevaría su propia cuenta. Con una sola instancia es suficiente; a mayor escala iría en WAF o en un almacén compartido.
3. **Sin WAF**, por costo (requiere ALB o CloudFront). No hay reglas administradas contra bots o firmas conocidas delante de la app.
4. **Dominio `sslip.io`.** El nombre resuelve a la IP elástica por medio de un servicio DNS de terceros. Si ese servicio fallara o se comprometiera, el nombre dejaría de resolver o podría apuntar a otro lado (el certificado de Let's Encrypt sigue ligado al nombre). Tampoco hay un dominio propio para firmar el correo con DKIM ni publicar DMARC.
5. **El escaneo de imágenes informa, pero no detiene el pipeline, y es el básico de ECR.** El 9 de diciembre de 2026 la imagen anterior (`be7532f`, Node 20) tenía 64 hallazgos en paquetes de Alpine (6 CRITICAL, 36 HIGH, 20 MEDIUM, 2 LOW); se corrigió pasando a `node:22-alpine` con `apk upgrade` en la etapa `runtime`, y la imagen desplegada (`f29edec`) tiene 0 hallazgos. Pero si una versión futura trae hallazgos críticos, el pipeline la despliega igual: falta un paso que consulte el escaneo y se detenga. El escaneo básico tampoco revisa las dependencias de npm (ver el límite 11). El detalle por paquete se consulta en ECR (ver el [RUNBOOK](aws/RUNBOOK.md#vulnerabilidades-en-la-imagen)).
6. **Los permisos van dentro del JWT.** Si a un usuario se le quita un rol, el cambio no surte efecto hasta que su token vence (8 horas como máximo). No hay lista de revocación.
7. **Cookies de interfaz legibles por JavaScript.** Además del token (`httpOnly`), el login pone `inventrack-user`, `inventrack-email` e `inventrack-role` sin `httpOnly` para la interfaz. No dan acceso (la autorización usa solo el JWT), pero un XSS podría leer el nombre y el correo.
8. **Correo del proveedor parcialmente visible para la cuenta demo.** En `/alertas`, la cuenta demo ve el destinatario enmascarado (inicial y dominio, con el formato `a***@empresa.com`). Revela el proveedor de correo y una letra. Lo correcto sería mostrar un texto fijo al rol demo o usar un buzón dedicado de InvenTrack. Por eso la captura de Alertas del README está retocada.
9. **Una sola instancia y una sola zona.** Una falla de zona deja el sitio caído hasta recuperar la instancia (ver "Decisiones" en el [README](../README.md#decisiones-y-qué-haría-a-mayor-escala)).
10. **Secretos sin rotación automática.** `JWT_SECRET` y la contraseña del usuario de la app se generan una vez con Terraform. Además, `random_password` deja sus valores en el estado de Terraform, que se trata como material sensible (bucket privado, cifrado y versionado, con acceso solo del administrador).
11. **Sin escaneo de dependencias en CI.** No hay Dependabot ni `npm audit` en el pipeline.
12. **Límites que mostraron los simulacros en producción.** El 9 de diciembre de 2026 se ejercitaron contra AWS el despliegue desde GitHub por OIDC (ejecución [48289963467](https://github.com/JovanySk/inventrack/actions/runs/48289963467), con la verificación de `deploy/` en S3 y la prueba de humo), el rollback automático con una imagen rota, una caída simulada con alarma y correo, y la restauración de un respaldo en una base temporal (52 productos, 7 categorías, 1010 movimientos y 3 usuarios); todo funcionó (ver el [postmortem](aws/POSTMORTEM-simulacro-2026-12-09.md)). Siguen siendo límites: la caída tardó ~7 minutos en detectarse (la Lambda mide cada 5 minutos y la alarma exige 2 periodos), una interrupción de ~25 s como la del rollback no se ve en esa métrica, `restart: unless-stopped` no levanta un contenedor detenido a mano, y los avisos solo llegan por correo.
13. **Políticas administradas amplias en el rol del servidor.** `AmazonSSMManagedInstanceCore` concede `ssm:GetParameter` y `ssm:GetParameters` sobre cualquier recurso, así que el límite a `/inventrack/*` de la política propia no restringe nada en la práctica: quien obtuviera las credenciales del rol podría leer cualquier parámetro de la cuenta. Hoy la cuenta solo tiene los parámetros de InvenTrack, y la guardia de IMDS impide que los contenedores lleguen a esas credenciales. La corrección es sustituir la política administrada por una propia con solo los permisos de `ssm`, `ssmmessages` y `ec2messages` que necesita el agente.
14. **Token de confirmación en la URL.** El enlace de confirmación de registro lleva el token en la cadena de consulta, y Caddy la registra completa en CloudWatch. Quien pueda leer el grupo `/inventrack/caddy` podría confirmar una cuenta pendiente durante 24 horas (la cuenta igual requiere la aprobación de un administrador). Se corrige enviando el token por POST desde una página de confirmación o filtrando la URI en el log de Caddy.
15. **SES en sandbox.** La cuenta de SES no tiene acceso de producción: solo entrega a identidades verificadas (hoy, la del operador) con un límite de 200 correos al día y 1 por segundo. Las alertas de stock funcionan porque van a esa dirección, pero el correo de confirmación de registro no llega a visitantes. Se resuelve solicitando el acceso de producción de SES, idealmente con un dominio propio y DKIM.

## Cómo reportar una vulnerabilidad

Si encuentras un problema de seguridad:

1. **No abras un issue público.** Usa el reporte privado de vulnerabilidades del repositorio (pestaña **Security → Report a vulnerability** en GitHub). Si no está disponible, contacta al autor por su perfil de GitHub ([@JovanySk](https://github.com/JovanySk)) y pide un canal privado.
2. Incluye la ruta o el componente afectado, los pasos para reproducirlo y el impacto que ves.
3. Prueba solo con la cuenta demo pública. No intentes acceder a datos de otras cuentas, no hagas pruebas de carga o denegación de servicio y no uses herramientas automatizadas agresivas contra el sitio.

Respondo en cuanto pueda; es un proyecto personal, así que no hay un plazo garantizado. Las correcciones se documentan en el historial de commits.
