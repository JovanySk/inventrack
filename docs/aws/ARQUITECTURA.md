# InvenTrack en AWS: arquitectura de producción

InvenTrack corre en AWS (us-east-2, Ohio) en https://inventrack.3.130.221.112.sslip.io. La infraestructura está en Terraform ([`infra/`](../../infra/)). Usa una base de datos administrada y privada, respaldos diarios con un script de prueba de restauración, monitoreo con alarmas y detección de amenazas, y tiene un pipeline para desplegar desde GitHub sin llaves permanentes. Estado verificado el 9 de diciembre de 2026.

> **Ejercitado en producción el 9 de diciembre de 2026.** El primer despliegue automático desde GitHub terminó con éxito (ejecución [48289963467](https://github.com/JovanySk/inventrack/actions/runs/48289963467), commit `f29edec`, la versión que corre hoy). Ese mismo día se forzó un rollback automático con una imagen rota, se simuló una caída del sitio con alarma y correo, y se restauró un respaldo de producción en una base temporal. Resultados en el [README](../../README.md#pruebas-de-operación-realizadas) y en el [postmortem](POSTMORTEM-simulacro-2026-12-09.md).

## Diagrama

```mermaid
flowchart LR
    U[Usuario] -->|HTTPS 443| EIP[IP elástica]
    subgraph AWS["AWS us-east-2 (Ohio)"]
      subgraph VPC["VPC 10.20.0.0/16 (2 zonas)"]
        subgraph PUB["Subredes públicas 10.20.0.0/24 y 10.20.1.0/24"]
          EC2["EC2 t3.micro · Amazon Linux 2023<br/>Docker Compose: Caddy (HTTPS) + app Astro/Node<br/>IMDSv2, hop limit 1, guardia de iptables"]
        end
        subgraph PRIV["Subredes privadas 10.20.10.0/24 y 10.20.11.0/24 (sin ruta a internet)"]
          RDS[("RDS PostgreSQL 16.16 · db.t4g.micro<br/>cifrada · SSL obligatorio<br/>respaldos automáticos 7 días")]
        end
      end
      ECR[(ECR<br/>imágenes Docker)]
      S3[(S3<br/>respaldos diarios y archivos de deploy)]
      SM[Secrets Manager / Parameter Store]
      CW[CloudWatch<br/>métricas · logs · 11 alarmas · tablero]
      SNS[SNS] --> MAIL[Correo del operador]
      SES[SES] --> PROV[Correo de alertas de stock]
      L[Lambda de disponibilidad<br/>cada 5 min] -->|GET /api/health| EIP
      GD[GuardDuty] -->|severidad 4 o más| EB[EventBridge]
      CT[CloudTrail multirregión] --> S3A[(S3 auditoría<br/>365 días)]
      ROLAPP[Rol inventrack-app-correo<br/>solo ses:SendEmail]
    end
    EIP --> EC2
    EC2 -->|5432 TLS verify-full, solo desde el grupo web| RDS
    EC2 --> ECR & S3 & SM & CW
    EC2 -->|sts:AssumeRole cada 15 min| ROLAPP
    ROLAPP -.->|credenciales temporales para la app| SES
    L --> CW
    CW --> SNS
    EB --> SNS
    GH[GitHub Actions<br/>ambiente produccion] -->|OIDC: credenciales temporales| ECR
    GH -->|SSM Run Command<br/>documento inventrack-desplegar| EC2
```

## Componentes y por qué

| Componente | Decisión | Por qué |
|---|---|---|
| Red | VPC propia con dos subredes públicas y dos privadas en dos zonas. El servidor va en una pública y la base en las privadas. El grupo de seguridad por defecto se deja sin reglas. | La base no se puede alcanzar desde internet. No hay NAT Gateway: la base no necesita salir y así no hay costo extra. |
| Servidor | EC2 `t3.micro`, Amazon Linux 2023, disco gp3 de 20 GiB cifrado, créditos de CPU `standard`, swap de 1 GB | Costo bajo y predecible. Sin cargos por ráfagas de CPU. |
| Metadatos (IMDS) | Solo IMDSv2, `http_put_response_hop_limit = 1`, y el servicio `inventrack-imds-guard` con una regla en `DOCKER-USER` que rechaza 169.254.169.254 para todos los contenedores | Ningún contenedor puede obtener las credenciales del rol de la instancia, que leen el secreto maestro de RDS, los respaldos y los parámetros. El hop limit falla en cerrado aunque la regla de iptables no se aplique. |
| Correo (SES) | Identidad verificada del operador. La cuenta sigue en el *sandbox* de SES (sin acceso de producción): solo entrega a direcciones verificadas, hasta 200 correos al día y 1 por segundo. | Basta para las alertas de stock, que van al operador. El correo de confirmación de registro no llega a visitantes hasta solicitar el acceso de producción. |
| Credenciales de la app | `deploy/app-credenciales.sh` asume el rol `inventrack-app-correo` cada 15 minutos (timer de systemd) y deja credenciales de 1 hora en `/var/lib/inventrack/app-aws`, montado como solo lectura en `/aws`. El SDK las lee con `credential_process` (`AWS_CONFIG_FILE=/aws/config`, `AWS_EC2_METADATA_DISABLED=true`). | La app solo puede enviar correo por SES, y solo desde el remitente configurado (`ses:FromAddress`). |
| Acceso | **Sin SSH ni puerto 22**: administración con SSM Session Manager | No hay llaves que robar ni puertos expuestos. Todo queda en CloudTrail. |
| App | Contenedor de solo lectura, usuario `node`, `cap_drop: ALL`, `no-new-privileges`, 512 MB de memoria, red bridge propia `172.30.0.0/24` | Si alguien explotara la app, tendría muy poco margen. |
| HTTPS | Caddy 2.8.4 obtiene y renueva el certificado de Let's Encrypt y aplica HSTS, CSP y las demás cabeceras de seguridad | Dominio gratuito `sslip.io`, que apunta a la IP elástica. |
| Base de datos | RDS PostgreSQL 16.16 `db.t4g.micro`, cifrada, `rds.force_ssl=1`, conexión con verificación del certificado, protección contra borrado, snapshot final y consultas lentas (más de 1 s) enviadas a CloudWatch | AWS administra los respaldos automáticos, los parches menores y la recuperación. |
| Usuarios de BD | Maestro `inventrack_admin` (contraseña en Secrets Manager, generada por RDS) y `inventrack_app` (solo lectura y escritura de datos, máximo 20 conexiones) | Mínimo privilegio: la app no puede borrar tablas ni crear usuarios. |
| Secretos | Secrets Manager (maestro de RDS) y Parameter Store SecureString (`jwt_secret`, `db_app_password`, `cuentas/admin_password`, `cuentas/empleado_password`). `deploy.sh` genera en cada despliegue un `.env` con permisos 600. | Ningún secreto vive en git, en la imagen ni en el código de Terraform. |
| Imágenes | ECR con tags inmutables (SHA de git de 40 caracteres), escaneo al subir y una regla de ciclo de vida que conserva las 10 entradas más recientes (con o sin tag). Una imagen subida como índice OCI con atestación ocupa tres entradas (índice, imagen y atestación); así quedó la versión actual (`f29edec`), construida en GitHub Actions con el builder por defecto (buildx). El escaneo de ECR queda en el manifiesto de la imagen de plataforma (digest interno), no en el tag del índice. | Cada versión desplegada se puede rastrear hasta su commit exacto. |
| CI/CD | GitHub Actions: pruebas y build + validación de Terraform → build y push a ECR → verificación de `deploy/` en S3 → despliegue por SSM → prueba de humo. Primera ejecución correcta: [48289963467](https://github.com/JovanySk/inventrack/actions/runs/48289963467) (9 de diciembre de 2026). | GitHub entra a AWS con **OIDC**. La política de confianza exige `aud = sts.amazonaws.com` y el `sub` inmutable del repositorio en el ambiente `produccion` (`repo:JovanySk@<id>/inventrack@<id>:environment:produccion`, variable `github_oidc_sub_prefix`); la regla de ramas del ambiente solo admite `main`. STS no evalúa `job_workflow_ref` en los tokens de GitHub, por eso no se usa. |
| Documento de despliegue | Documento SSM propio `inventrack-desplegar`: solo ejecuta `/opt/inventrack/deploy.sh {{ tag }}` con `tag` validado por `^[0-9a-f]{40}$`. El rol de GitHub solo puede usar `ssm:SendCommand` con ese documento y esa instancia. | GitHub no puede ejecutar comandos arbitrarios como root en el servidor. |
| Archivos de despliegue | `deploy/*` los sube **solo Terraform** a `s3://inventrack-<cuenta>/deploy/`. El workflow compara su MD5 con el commit y se detiene si difieren. | El rol de GitHub no puede escribir scripts que corren como root. |
| Rollback | `deploy.sh` guarda `compose.yml` y `Caddyfile` antes de actualizar. Si la versión nueva no queda `healthy` en 2 minutos, regresa a la imagen **y** a la configuración anteriores. `pull` y `up` tienen límites de tiempo (300 s y 150 s), así que una app que se reinicia en bucle también termina en rollback. | Un mal cambio no deja el sitio caído. |
| Migraciones | `db-init.sh` corre antes de tocar los contenedores: esquema y datos demo solo si la base está vacía, migraciones idempotentes, rol de la app y contraseñas de producción de admin y empleado | Si la base falla, la versión actual sigue corriendo intacta. |
| Respaldos | Automáticos de RDS (7 días) + `pg_dump` diario a S3 (30 días, cifrado, versionado) + `restore.sh` para probar la restauración (probado en producción el 9 de diciembre de 2026 a las 11:08 UTC: 52 productos, 7 categorías, 1010 movimientos y 3 usuarios restaurados en una base temporal, que después se eliminó). La métrica `HorasDesdeUltimoRespaldo` cuenta desde la marca de instalación mientras no exista el primer respaldo. | Dos capas, y un respaldo solo cuenta si se probó restaurarlo. Sin falsas alarmas en un servidor nuevo. |
| Monitoreo | Agente de CloudWatch (memoria, disco y swap), logs JSON de la app y de Caddy, salida de los despliegues en `/inventrack/despliegues`, 11 alarmas y un tablero | Me entero antes que el usuario. |
| Disponibilidad | Una Lambda (python3.12, 128 MB), disparada cada 5 minutos por EventBridge Scheduler, pide `/api/health` desde fuera y publica `Disponible` y `LatenciaMs` | Mide la disponibilidad como la vive el usuario. |
| Autorreparación | Alarmas que recuperan la instancia (falla de hardware) o la reinician (sistema operativo colgado) | Se recupera sin intervención. |
| Detección de amenazas | GuardDuty (fuentes básicas e inicios de sesión de RDS; protecciones de pago adicionales apagadas). Los hallazgos de severidad 4 o mayor llegan por EventBridge al SNS de alarmas. | Accesos sospechosos o credenciales usadas desde fuera llegan al correo en minutos. |
| Auditoría | CloudTrail `inventrack-auditoria`: multirregión, con servicios globales y validación de integridad, en un bucket propio (versionado, solo TLS, 365 días) | Queda registro de quién hizo qué y cuándo. |
| Cuenta | Bloqueo de acceso público a S3 en toda la cuenta, cifrado EBS por defecto, política de contraseñas IAM e IAM Access Analyzer | Medidas sin costo para toda la cuenta. |
| Costos | Presupuesto `limite-mensual-5usd` con avisos al 20 % y al 100 % del gasto real y al 100 % del pronóstico (creado a mano, fuera de Terraform). Detalle en [`docs/COSTOS.md`](../COSTOS.md). | Control del gasto desde el primer día. |
| Fuera de Terraform | El bucket del estado, el presupuesto y el ambiente `produccion` de GitHub se crearon una sola vez a mano (ver abajo). | Son prerrequisitos del propio Terraform o viven fuera de AWS. |

## Alarmas

Las 11 alarmas avisan al tema SNS `inventrack-alarmas` cuando entran en ALARM y cuando regresan a OK. El 9 de diciembre de 2026 a las 11:46 UTC estaban todas en OK. Ese día, `inventrack-sitio-caido` se probó con una caída simulada: entró en ALARM a las 11:36:40 UTC, unos 7 minutos después de detener la app, y SNS entregó el correo de alarma y el de recuperación (ver el [postmortem](POSTMORTEM-simulacro-2026-12-09.md)). El periodo en ALARM de 09:50 a 10:36 UTC del mismo día fue la puesta en marcha, antes del primer despliegue, no una falla.

| Alarma | Condición | Datos faltantes | Acción |
|---|---|---|---|
| `inventrack-sitio-caido` | `Disponible` < 1 en 2 periodos de 5 min | cuentan como falla | Correo |
| `inventrack-errores-app` | más de 5 errores (`level` ERROR o FATAL) en 5 min | no cuentan | Correo |
| `inventrack-ec2-cpu-alta` | CPU > 80 % durante 15 min | — | Correo |
| `inventrack-ec2-memoria-alta` | memoria > 90 % durante 10 min | cuentan como falla | Correo |
| `inventrack-ec2-disco-lleno` | disco `/` > 80 % | — | Correo |
| `inventrack-ec2-falla-hardware` | `StatusCheckFailed_System` en 2 min | — | **Recupera la instancia** + correo |
| `inventrack-ec2-falla-instancia` | `StatusCheckFailed_Instance` en 3 min | — | **Reinicia la instancia** + correo |
| `inventrack-rds-cpu-alta` | CPU de la BD > 80 % durante 15 min | — | Correo |
| `inventrack-rds-espacio-bajo` | menos de 2 GiB libres | — | Correo |
| `inventrack-rds-creditos-cpu-cobrados` | `CPUSurplusCreditsCharged` > 0 en una hora (las `t4g` de RDS siempre son unlimited) | no cuentan | Correo |
| `inventrack-respaldo-fallido` | `HorasDesdeUltimoRespaldo` > 26 | cuentan como falla | Correo |

Además, la regla de EventBridge `inventrack-guardduty-hallazgos` envía al mismo tema los hallazgos de GuardDuty de severidad 4 o mayor.

Las alarmas que cuentan los datos faltantes como falla (`sitio-caido`, `memoria-alta` y `respaldo-fallido`) también se disparan si la Lambda, el agente de CloudWatch o el timer de métricas dejan de publicar. Es intencional: el silencio también es una falla. Cada alarma incluye en su descripción el enlace a su procedimiento en el [RUNBOOK](RUNBOOK.md).

## Logs

| Grupo | Contenido | Retención |
|---|---|---|
| `/inventrack/app` | Logs JSON de la app (pino) | 30 días |
| `/inventrack/caddy` | Accesos de Caddy en JSON (alimenta la métrica `Respuestas5xx`) | 14 días |
| `/inventrack/sistema` | Arranque del servidor (bootstrap) | 14 días |
| `/inventrack/despliegues` | Salida completa de cada `deploy.sh` vía SSM | 30 días |
| `/aws/rds/instance/inventrack-db/postgresql` | Logs de PostgreSQL y consultas de más de 1 s | 14 días |
| `/aws/lambda/inventrack-uptime` | Resultado de cada chequeo externo | 7 días |

## Costo estimado

Unos 28–32 USD al mes con precios de lista; hoy los cubren créditos de AWS. El desglose y la alternativa mínima para un negocio pequeño están en [`docs/COSTOS.md`](../COSTOS.md).

## Cómo reproducirla

Requisitos: Terraform 1.10 o más reciente y AWS CLI con credenciales temporales (por ejemplo `aws login` o SSO).

Una sola vez, antes del primer `init`, crear el bucket del estado (privado, cifrado y versionado) y poner su nombre en el backend de [`infra/versions.tf`](../../infra/versions.tf):

```bash
CUENTA=$(aws sts get-caller-identity --query Account --output text)
B=inventrack-tfstate-$CUENTA
aws s3api create-bucket --bucket "$B" --region us-east-2 \
  --create-bucket-configuration LocationConstraint=us-east-2
aws s3api put-public-access-block --bucket "$B" --public-access-block-configuration \
  BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true
aws s3api put-bucket-versioning --bucket "$B" --versioning-configuration Status=Enabled
aws s3api put-bucket-encryption --bucket "$B" --server-side-encryption-configuration \
  '{"Rules":[{"ApplyServerSideEncryptionByDefault":{"SSEAlgorithm":"AES256"}}]}'
```

El presupuesto también se crea una vez, en la consola (**Billing → Budgets**, presupuesto de costo mensual de 5 USD con avisos al 20 % y al 100 % del gasto real y al 100 % del pronóstico) o con `aws budgets create-budget`.

Después, la infraestructura:

```bash
cd infra
cp terraform.tfvars.example terraform.tfvars   # poner el correo de alertas
terraform init
terraform plan -out plan.tfplan && terraform apply plan.tfplan
```

Después:

1. Confirmar los correos de suscripción de SNS y de verificación de SES.
2. En GitHub, crear el ambiente `produccion` con una regla de despliegue que solo admita la rama `main`, y definir en él las variables (no son secretos): `AWS_DEPLOY_ROLE_ARN` (salida `github_deploy_role_arn`), `ECR_REPOSITORY` (`ecr_repositorio`), `INSTANCE_ID` (`instance_id`) y `APP_URL` (`url`).
3. Hacer push a `main`. El primer despliegue crea el esquema, carga los datos demo, crea el usuario de BD de la app y aplica las contraseñas de producción.
4. Probar la restauración: por SSM, `sudo /opt/inventrack/restore.sh`.

Si el primer workflow falla en el paso de OIDC al asumir el rol, revisar el formato del claim `sub` del repositorio con `gh api repos/OWNER/REPO/actions/oidc/customization/sub` y ajustar `github_oidc_sub_prefix` en [`infra/variables.tf`](../../infra/variables.tf). Con identificadores inmutables, el `sub` lleva `usuario@id/repo@id`.

Cualquier cambio en `deploy/` requiere `terraform apply` antes del push; si no, el workflow se detiene en la verificación de S3.
