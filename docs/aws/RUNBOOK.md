# Runbook de operación: InvenTrack en AWS

Procedimientos para atender cada alarma, los hallazgos de GuardDuty y las tareas de operación. Regla general: **primero restablecer el servicio, después buscar la causa de fondo y documentarla** (qué pasó, impacto, causa, acciones). Ejemplo de postmortem sin culpables: [simulacros del 9 de diciembre de 2026](POSTMORTEM-simulacro-2026-12-09.md).

Región: `us-east-2`. Las alarmas llegan por correo desde el tema SNS `inventrack-alarmas`, y cada una enlaza a su sección de este documento.

## Acceso y comandos básicos

Conectarse al servidor (sin SSH; queda registrado en CloudTrail):

```bash
aws ssm start-session --target <instance-id> --region us-east-2   # salida "conectar_por_ssm" de Terraform
sudo -i
cd /opt/inventrack
```

Comandos que se usan en casi todos los casos:

```bash
docker compose --env-file .compose.env ps                      # estado de los contenedores
docker compose --env-file .compose.env logs --tail 100 caddy   # caché local reciente; el historial completo está en CloudWatch
docker exec inventrack-app-1 node -e "fetch('http://127.0.0.1:3000/api/health').then(r=>r.text()).then(console.log)"
df -h /  ;  free -h  ;  uptime
systemctl list-timers 'inventrack-*'                           # respaldo, métrica, limpieza, credenciales de la app
aws ssm get-parameter --name /inventrack/image_tag --query Parameter.Value --output text   # versión en producción
```

El puerto 3000 de la app no está publicado en el host; por eso el chequeo se hace con `docker exec`.

En CloudWatch Logs Insights, grupo `/inventrack/app`, para ver los últimos errores:

```
fields @timestamp, msg, path, requestId | filter level = 'ERROR' | sort @timestamp desc | limit 50
```

Salida completa de un despliegue: grupo `/inventrack/despliegues`, con el ID de comando que imprime el workflow.

---

## sitio-caido

`Disponible` < 1 en dos chequeos seguidos (10 min). También salta si la Lambda deja de publicar.

1. Confirmar desde fuera: `curl -sS -o /dev/null -w '%{http_code}\n' https://inventrack.3.130.221.112.sslip.io/api/health`.
   - Si responde 200, revisar la Lambda: grupo `/aws/lambda/inventrack-uptime` (errores de red o TLS) y el horario `inventrack-uptime-5min`.
2. ¿La instancia está corriendo y pasa los status checks? `aws ec2 describe-instance-status --instance-ids <id> --include-all-instances`.
3. Entrar por SSM y revisar `docker compose ps`. Si `app` no está `healthy`, buscar en CloudWatch (`/inventrack/app`) el error de arranque.
4. Si `/api/health` responde `"db":"error"`, ir a [base-de-datos](#base-de-datos).
5. Si `caddy` no arranca o falla el certificado, revisar sus logs (grupo `/inventrack/caddy`) y que los puertos 80 y 443 sigan abiertos en el grupo `inventrack-web`.
6. ¿Hubo un despliegue reciente? Regresar a la versión anterior (ver [Rollback manual](#despliegue-manual-y-rollback)).
7. Si el contenedor de la app está detenido (`Exited`) y no hubo un despliegue reciente, redesplegar la versión actual: `aws ssm send-command ... --document-name inventrack-desplegar --parameters tag=$(aws ssm get-parameter --name /inventrack/image_tag --query Parameter.Value --output text)` (comando completo en [Despliegue manual y rollback](#despliegue-manual-y-rollback)). `restart: unless-stopped` no levanta un contenedor detenido a mano.
8. Al restablecer el servicio, escribir el postmortem.

> **Probado el 9 de diciembre de 2026** con una caída simulada (`docker stop` del contenedor de la app a las 11:29:28 UTC): la alarma entró en ALARM a las 11:36:40 UTC (~7 min 12 s de detección, por la medición cada 5 minutos y los 2 periodos), llegó el correo, el redespliegue con el paso 7 terminó a las 11:38:07 UTC y la alarma regresó a OK a las 11:41:40 UTC con su correo de recuperación. Ver el [postmortem](POSTMORTEM-simulacro-2026-12-09.md#simulacro-1-sitio-caído).

> Nota: los datos de `Disponible` empiezan el 9 de diciembre de 2026 a las 03:50 (hora de México; 09:50 UTC), con valor 0 hasta el periodo de las 04:30. Fue la puesta en marcha: la Lambda midió antes del primer despliegue (04:31; 10:31 UTC) y recibía `Connection refused`, así que la alarma estuvo en ALARM de 03:50 a 04:36 (09:50 a 10:36 UTC). No fue una falla en producción.

## errores-app

Más de 5 líneas con `level` ERROR o FATAL en 5 minutos.

1. Logs Insights con la consulta de arriba, agrupando por `path` y `msg`: `stats count() by path, msg`.
2. Cada respuesta 500 trae un `requestId` (cuerpo y cabecera `X-Request-Id`); buscarlo para ver el error completo.
3. Si empezó con un despliegue, hacer rollback y abrir un issue con la evidencia (sin datos sensibles).
4. Si son errores de SES, revisar [credenciales de la app](#credenciales-de-la-app-ses).

## cpu-alta

1. `top` en el servidor: ¿es el proceso `node`?
2. Revisar si hay mucho tráfico (logs de Caddy, grupo `/inventrack/caddy`), muchos 429 por el límite de peticiones o un ciclo en la app.
3. Mitigar con `docker compose --env-file .compose.env restart app`. Si la carga es legítima y constante, proponer una instancia más grande (cambio planeado de `instance_type` en Terraform).

## memoria-alta

Memoria > 90 % durante 10 min. **También salta si el agente de CloudWatch deja de enviar datos.**

1. `free -h` y `docker stats --no-stream`.
2. Si no hay datos: `systemctl status amazon-cloudwatch-agent` y reiniciarlo.
3. La app tiene un límite de 512 MB y Caddy de 128 MB. Los reinicios por memoria se ven en `docker inspect inventrack-app-1 --format '{{.RestartCount}} {{.State.OOMKilled}}'`.
4. Mitigar con `docker compose --env-file .compose.env restart app` y buscar la fuga en los logs.

## disco-lleno

1. `df -h /` y `du -xh / --max-depth=2 2>/dev/null | sort -h | tail`.
2. Casi siempre son imágenes viejas: `docker image prune -af` (el timer `inventrack-limpieza` lo hace cada semana con las de más de 7 días).
3. Los logs de los contenedores van a CloudWatch con el driver `awslogs`. Docker guarda además una caché local rotada (*dual logging*, la que usa `docker compose logs`), que está limitada por tamaño y no debería llenar el disco; la copia completa está en CloudWatch.

## instancia-caida

Las alarmas de status check **recuperan o reinician la instancia solas**. Al recibir el correo:

1. Esperar de 5 a 10 minutos y verificar `/api/health`.
2. Docker y los contenedores arrancan solos (`restart: unless-stopped`). La guardia de IMDS (`inventrack-imds-guard.service`) se vuelve a aplicar al arrancar Docker, y el timer de credenciales de la app corre un minuto después del arranque.
3. Si no regresa, revisar en la consola EC2 → Monitoreo → captura de pantalla de la instancia, y el log del sistema.

## base-de-datos

Aplica a `rds-cpu-alta`, `rds-espacio-bajo` y `rds-creditos-cpu-cobrados`.

1. Consola RDS → `inventrack-db` → Monitoreo (CPU, conexiones, espacio y `CPUCreditBalance`).
2. Consultas lentas: grupo `/aws/rds/instance/inventrack-db/postgresql` (se registran las de más de 1 s).
3. **Créditos cobrados**: las `t4g` de RDS siempre están en modo unlimited; si la CPU agota sus créditos, AWS cobra el excedente. Buscar la consulta o el proceso que mantiene la CPU alta. Si la carga es legítima, evaluar una clase mayor (cambio planeado de `db_instance_class`).
4. **Espacio bajo**: revisar las tablas grandes. Aumentar el almacenamiento es un cambio planeado (`db_allocated_storage` en Terraform; no hay autoescalado a propósito).
5. Conexiones agotadas: el usuario de la app tiene un máximo de 20 conexiones y el pool de la app usa 10.

## respaldo

`HorasDesdeUltimoRespaldo` > 26. **También salta si la métrica deja de publicarse.**

1. Ver el último intento: `journalctl -u inventrack-backup --since "2 days ago"` y `journalctl -u inventrack-backup-metric --since "3 hours ago"`.
2. Ejecutar a mano: `/opt/inventrack/backup.sh`.
3. Probar la restauración del último respaldo: `/opt/inventrack/restore.sh` (crea una base temporal, cuenta filas y la borra). Última prueba en producción: 9 de diciembre de 2026 a las 11:08 UTC, con `inventrack-20261209T103418Z.dump`: 52 productos, 7 categorías, 1010 movimientos de inventario y 3 usuarios; la base temporal se eliminó.
4. En un servidor nuevo, mientras no exista el primer respaldo, las horas se cuentan desde `/var/lib/inventrack/instalado`. Si la alarma salta el primer día, revisar que el timer `inventrack-backup.timer` esté activo.

## credenciales-de-la-app-ses

La app envía correo con credenciales temporales del rol `inventrack-app-correo`, que renueva cada 15 minutos `app-credenciales.sh` (duran 1 hora).

1. `systemctl status inventrack-app-credenciales.timer` y `journalctl -u inventrack-app-credenciales --since "1 hour ago"`.
2. `ls -l /var/lib/inventrack/app-aws/`: `ses.json` debe ser reciente, con dueño `root:1000` y permisos 640. Nunca imprimir su contenido.
3. Renovar a mano: `/opt/inventrack/app-credenciales.sh`.
4. Si el parámetro `/inventrack/config/app_correo_role` falta, correr `terraform apply`.

## guardia-de-imds

Comprobar que ningún contenedor llega a IMDS:

```bash
systemctl status inventrack-imds-guard
iptables -w -n -L DOCKER-USER --line-numbers | grep inventrack-imds    # debe haber una regla REJECT
aws ec2 describe-instances --instance-ids <id> --query 'Reservations[0].Instances[0].MetadataOptions'   # HttpTokens=required, HttpPutResponseHopLimit=1
```

Si falta la regla: `/opt/inventrack/host-hardening.sh` (es idempotente).

---

## hallazgos-de-guardduty

GuardDuty envía al correo de alarmas los hallazgos de severidad 4 o mayor (media y alta) con el formato `GuardDuty (severidad N) en us-east-2: <tipo>. <resumen>`.

### Ver el hallazgo

```bash
DET=$(aws guardduty list-detectors --query 'DetectorIds[0]' --output text)
aws guardduty list-findings --detector-id "$DET" \
  --finding-criteria '{"Criterion":{"service.archived":{"Eq":["false"]}}}'
aws guardduty get-findings --detector-id "$DET" --finding-ids <id> \
  --query 'Findings[0].{tipo:Type,sev:Severity,recurso:Resource.ResourceType,detalle:Description,primera:Service.EventFirstSeen,ultima:Service.EventLastSeen}'
```

### Clasificar y actuar

| Tipo de hallazgo (ejemplos) | Qué significa | Qué hacer |
|---|---|---|
| `Recon:EC2/PortProbeUnprotectedPort`, `Recon:EC2/Portscan` sobre 80/443 | Escaneos de internet contra los puertos públicos | Esperado en un sitio público. Comprobar que solo estén abiertos 80 y 443; archivar. Si se repite mucho, crear un filtro de supresión con Terraform (`aws_guardduty_filter`). |
| `UnauthorizedAccess:IAMUser/InstanceCredentialExfiltration.OutsideAWS` o `.InsideAWS` | Credenciales del rol de la instancia usadas desde otra máquina | **Crítico.** 1) En IAM, rol `inventrack-ec2` → **Revocar sesiones activas**. 2) Revisar en CloudTrail qué llamadas hizo esa credencial. 3) Verificar la [guardia de IMDS](#guardia-de-imds) y el hop limit. 4) Rotar los secretos que ese rol puede leer (ver abajo). |
| Hallazgos sobre el rol `inventrack-github-deploy` o `inventrack-app-correo` | Uso anómalo del rol de despliegue o del de correo | Revocar las sesiones activas del rol. Para el de GitHub, revisar los eventos `AssumeRoleWithWebIdentity` en CloudTrail y las ejecuciones del workflow; para el de correo, la actividad de SES. |
| `CryptoCurrency:EC2/*`, `Backdoor:EC2/*`, `Trojan:EC2/*` | El servidor se comunica con infraestructura maliciosa | **Crítico.** Aislar: cambiar el grupo de seguridad de la instancia a uno sin reglas. Tomar un snapshot del volumen para analizarlo. Reemplazar la instancia con Terraform (`terraform apply -replace=aws_instance.web`), rotar secretos y volver a desplegar. |
| `CredentialAccess:RDS/*`, `Discovery:RDS/*` (inicios de sesión anómalos o fallidos) | Intentos o inicios de sesión inusuales en la base | Revisar el origen (la base solo acepta conexiones desde el grupo web, así que el origen sería el servidor). Rotar la contraseña afectada. |
| `Policy:IAMUser/RootCredentialUsage` | Se usó el usuario root de la cuenta | Confirmar que fui yo. Si no, cambiar la contraseña de root, revisar MFA y CloudTrail. |
| `Stealth:IAMUser/CloudTrailLoggingDisabled` | Alguien apagó CloudTrail | Volver a activarlo (`terraform apply`) e investigar quién lo hizo. |

### Rotar secretos si hubo compromiso

- Contraseña maestra de RDS: Secrets Manager → secreto de `inventrack-db` → **Rotar inmediatamente**.
- `JWT_SECRET` (invalida todas las sesiones) y contraseña del usuario de BD de la app: `terraform apply -replace=random_password.jwt -replace=random_password.db_app` y después volver a desplegar (`deploy.sh` reescribe `.env` y `db-init.sh` actualiza la contraseña del rol `inventrack_app`).
- Contraseñas de admin y empleado: `terraform apply -replace='random_password.cuentas["admin"]' -replace='random_password.cuentas["empleado"]'` y volver a desplegar.

### Cerrar

Archivar el hallazgo solo cuando se haya resuelto o se haya confirmado que es esperado, y anotar en el postmortem qué se hizo. Si la respuesta requirió un cambio a mano en la consola (por ejemplo, aislar la instancia), reflejarlo después en Terraform o revertirlo con `terraform apply`.

---

## Despliegue manual y rollback

El despliegue normal es automático con cada push a `main` (primera ejecución correcta: [48289963467](https://github.com/JovanySk/inventrack/actions/runs/48289963467), 9 de diciembre de 2026, commit `f29edec`). Para desplegar o regresar a mano una versión concreta (debe ser un SHA de 40 caracteres que exista en ECR):

```bash
# Desde una máquina con AWS CLI (igual que el workflow)
aws ssm send-command --instance-ids <id> --document-name inventrack-desplegar \
  --parameters tag=<sha-de-40-caracteres> \
  --cloud-watch-output-config CloudWatchOutputEnabled=true,CloudWatchLogGroupName=/inventrack/despliegues

# O dentro del servidor, como root
/opt/inventrack/deploy.sh <sha-de-40-caracteres>
```

`deploy.sh` sincroniza `deploy/` desde S3, corre las migraciones, renueva las credenciales de la app y levanta la versión. Si no queda `healthy` en 2 minutos, regresa sola a la imagen **y** a la configuración (`compose.yml`, `Caddyfile`) anteriores. Las etiquetas disponibles se ven con `aws ecr describe-images --repository-name inventrack`.

Si el workflow falla en "Verificar que los archivos de deploy/ en S3 son los de este commit": el commit cambió algo en `deploy/` y falta `terraform -chdir=infra apply`. Aplicar y volver a lanzar el workflow.

Si el workflow falla en el paso de OIDC (asumir el rol `inventrack-github-deploy`): comparar el claim `sub` real del repositorio (`gh api repos/OWNER/REPO/actions/oidc/customization/sub`) con la política de confianza. Este repositorio usa el formato inmutable `repo:JovanySk@<id>/inventrack@<id>:environment:produccion` (variable `github_oidc_sub_prefix` de [`infra/variables.tf`](../../infra/variables.tf)). STS no evalúa `job_workflow_ref` en los tokens de GitHub: una condición sobre ese claim hace que el rol nunca se pueda asumir. Las dos primeras ejecuciones del 9 de diciembre de 2026 fallaron por estas dos causas.

**Rollback automático probado** el 9 de diciembre de 2026: se desplegó con `inventrack-desplegar` una imagen rota a propósito (tag `f5838d6…`, con un `CMD` que termina con `exit 1`). `deploy.sh` registró `ERROR: no paso el chequeo de salud` 13 s después y a las 11:24:34 UTC `Rollback completado` a `f29edec`; `/inventrack/image_tag` no cambió y hubo ~25 s sin servicio. La imagen rota se conserva en ECR como evidencia. Ver el [postmortem](POSTMORTEM-simulacro-2026-12-09.md#simulacro-2-despliegue-de-una-imagen-rota-y-rollback-automático).

## Vulnerabilidades en la imagen

ECR escanea cada imagen al subirla. Si la imagen tiene un solo manifiesto (por ejemplo, construida con `docker build --provenance=false`), el resultado se consulta por tag:

```bash
aws ecr describe-image-scan-findings --repository-name inventrack --image-id imageTag=<sha> \
  --query 'imageScanFindings.findingSeverityCounts'
```

Las imágenes construidas en GitHub Actions (buildx) se suben como índice OCI: el escaneo no está en el tag, sino en el manifiesto de la imagen de plataforma (digest interno). Para encontrarlo:

```bash
aws ecr batch-get-image --repository-name inventrack --image-ids imageTag=<sha> \
  --accepted-media-types application/vnd.oci.image.index.v1+json \
  --query 'images[0].imageManifest' --output text      # el digest de la plataforma linux/amd64
aws ecr describe-image-scan-findings --repository-name inventrack --image-id imageDigest=<digest> \
  --query 'imageScanFindings.findingSeverityCounts'
```

Para corregir hallazgos en paquetes de Alpine: actualizar la base del `Dockerfile` (la etapa `runtime` ya corre `apk upgrade --no-cache`), hacer push a `main` y comprobar que el nuevo escaneo baje. Así se corrigió el 9 de diciembre de 2026: la imagen `be7532f` (Node 20) tenía 64 hallazgos (6 CRITICAL, 36 HIGH, 20 MEDIUM, 2 LOW) en paquetes de Alpine; la imagen `f29edec` (`node:22-alpine` con `apk upgrade`) tiene 0 en el escaneo básico.

## Cambios de infraestructura

Los recursos de la app van por Terraform (`infra/`), revisando `terraform plan` antes de `apply`. Quedan fuera, creados una sola vez a mano, el bucket del estado, el presupuesto `limite-mensual-5usd` y el ambiente `produccion` de GitHub (ver [ARQUITECTURA](ARQUITECTURA.md#cómo-reproducirla)). Fuera de eso, no se cambia nada a mano en la consola salvo para responder a un incidente, y ese cambio se refleja después en el código. Los comandos de diagnóstico por SSM Run Command quedan registrados en CloudTrail.
