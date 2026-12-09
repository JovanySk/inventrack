# InvenTrack: inventario para ferretería y papelería, en producción en AWS

Sistema web de inventario (Astro 4 SSR + PostgreSQL 16) con roles, alertas de stock bajo por correo e importación y exportación en XML. Corre en producción en AWS con infraestructura en Terraform, base de datos administrada y privada, respaldos diarios, monitoreo con alarmas y un pipeline de despliegue continuo sin llaves (OIDC) con rollback automático.

![AWS](https://img.shields.io/badge/AWS-us--east--2-FF9900?logo=amazonwebservices&logoColor=white)
![Terraform](https://img.shields.io/badge/IaC-Terraform-7B42BC?logo=terraform&logoColor=white)
![Docker](https://img.shields.io/badge/Docker-contenedores-2496ED?logo=docker&logoColor=white)
![PostgreSQL](https://img.shields.io/badge/PostgreSQL-16-4169E1?logo=postgresql&logoColor=white)
![Astro](https://img.shields.io/badge/Astro-4%20SSR-BC52EE?logo=astro&logoColor=white)
![Pruebas](https://img.shields.io/badge/pruebas-127%20pasan-2EA44F)
[![Desplegar en AWS](https://github.com/JovanySk/inventrack/actions/workflows/deploy.yml/badge.svg?branch=main)](https://github.com/JovanySk/inventrack/actions/workflows/deploy.yml)

<p align="center">
  <a href="https://inventrack.3.130.221.112.sslip.io"><b>Abrir la demo en vivo: https://inventrack.3.130.221.112.sslip.io</b></a><br>
  <sub>Cuenta pública de solo lectura: <code>demo@inventrack.com</code> / <code>demo123</code> (o el botón <b>Consulta</b> del login)</sub>
</p>

<p align="center">
  <img src="docs/screenshots/produccion/02-resumen.png" alt="Resumen de InvenTrack en producción con la cuenta demo" width="900">
</p>

> **Qué es y qué no es.** Es un proyecto personal y académico (materia TSBD, unidad 2) desplegado como un servicio de producción real: dominio con HTTPS, base de datos administrada, pipeline de CI/CD, alarmas y procedimientos de operación. No lo usa ninguna empresa. La cuenta demo es pública y de solo lectura; las cuentas de administrador y empleado de producción tienen contraseñas aleatorias guardadas en SSM Parameter Store.

## Contenido

- [En producción en AWS](#en-producción-en-aws)
- [Despliegue continuo](#despliegue-continuo)
- [Seguridad por capas](#seguridad-por-capas)
- [Observabilidad](#observabilidad)
- [Respaldos y recuperación](#respaldos-y-recuperación)
- [Pruebas de operación realizadas](#pruebas-de-operación-realizadas)
- [Costos](#costos)
- [Galería: la app en producción](#galería-la-app-en-producción)
- [Funcionalidades](#funcionalidades)
- [Desarrollo local](#desarrollo-local)
- [Pruebas](#pruebas)
- [Estructura del repositorio](#estructura-del-repositorio)
- [Documentación relacionada](#documentación-relacionada)
- [Decisiones y qué haría a mayor escala](#decisiones-y-qué-haría-a-mayor-escala)

---

## En producción en AWS

Toda la infraestructura de la app está en [`infra/`](infra/): Terraform 1.10+, proveedor AWS 6 y estado remoto en S3 cifrado y versionado, con bloqueo nativo. Quedan fuera de Terraform, creados una sola vez a mano, el bucket del estado, el presupuesto `limite-mensual-5usd` y el ambiente `produccion` de GitHub. La puesta en marcha también usó algunos comandos de SSM Run Command de diagnóstico (todos registrados en CloudTrail).

```mermaid
flowchart LR
    U([Usuario]) -->|HTTPS 443| EIP[IP elástica<br/>dominio sslip.io]

    subgraph AWS["AWS us-east-2 (Ohio)"]
      subgraph VPC["VPC 10.20.0.0/16"]
        subgraph PUB["Subred pública"]
          subgraph EC2["EC2 t3.micro · Amazon Linux 2023"]
            CADDY["Caddy 2.8<br/>HTTPS Let's Encrypt<br/>cabeceras de seguridad"]
            APP["Contenedor app<br/>Astro SSR / Node 22<br/>solo lectura, sin root"]
            CADDY --> APP
          end
        end
        subgraph PRIV["Subredes privadas (sin ruta a internet)"]
          RDS[("RDS PostgreSQL 16<br/>db.t4g.micro · cifrada<br/>SSL obligatorio")]
        end
      end

      ECR[("ECR<br/>tags inmutables<br/>escaneo al subir")]
      S3[("S3<br/>respaldos diarios<br/>archivos de deploy")]
      SSMP["SSM Parameter Store<br/>Secrets Manager"]
      SES["SES<br/>alertas de stock"]
      CW["CloudWatch<br/>logs · métricas · 11 alarmas · tablero"]
      SNS["SNS"] --> MAIL([Correo del operador])
      L["Lambda uptime<br/>cada 5 min"]
      GD["GuardDuty"]
      CT["CloudTrail<br/>multirregión"]
      EB["EventBridge"]
    end

    EIP --> CADDY
    APP -->|5432 TLS verificado| RDS
    APP -->|rol solo SES| SES
    EC2 --> ECR & S3 & SSMP & CW
    L -->|GET /api/health| EIP
    L --> CW
    CW --> SNS
    GD -->|hallazgos de severidad 4 o más| EB --> SNS
    CT -.->|eventos de API| GD

    GH["GitHub Actions<br/>ambiente produccion"] -->|OIDC: credenciales temporales| ECR
    GH -->|SSM Run Command<br/>documento inventrack-desplegar| EC2
```

### Servicios y por qué se eligió cada uno

| Servicio | Uso en InvenTrack | Por qué |
|---|---|---|
| **EC2** `t3.micro` (Amazon Linux 2023) | Corre Docker Compose con Caddy y la app ([`deploy/compose.yml`](deploy/compose.yml)) | Una sola instancia basta para el tráfico de una demo y mantiene el costo bajo. Disco gp3 de 20 GiB cifrado, solo IMDSv2, sin SSH. |
| **Caddy** (contenedor) | HTTPS automático con Let's Encrypt, cabeceras de seguridad y límite de tamaño de peticiones | Renueva los certificados solo y deja la configuración TLS en un archivo corto ([`deploy/Caddyfile`](deploy/Caddyfile)). Ocupa el lugar de un ALB, que costaría más que la instancia. |
| **RDS PostgreSQL 16** `db.t4g.micro` | Base de datos en subredes privadas | AWS administra parches, respaldos automáticos de 7 días y la protección contra borrado. Está cifrada y con `rds.force_ssl=1`. |
| **ECR** | Registro de imágenes Docker | Tags inmutables (cada imagen es un SHA de git), escaneo de vulnerabilidades al subir y una regla que conserva las 10 entradas más recientes del repositorio (ver la nota de retención en [COSTOS](docs/COSTOS.md)). |
| **S3** | Respaldos `pg_dump` diarios y archivos de despliegue | Privado, cifrado, versionado y solo por TLS. Los respaldos expiran a los 30 días. |
| **SSM** (Session Manager, Run Command, Parameter Store) | Administración sin SSH, despliegues y secretos | Sin puerto 22 ni llaves que robar; cada sesión y cada comando quedan en CloudTrail. Parameter Store SecureString no tiene costo. |
| **Secrets Manager** | Contraseña maestra de RDS | La genera y guarda RDS (`manage_master_user_password`); nunca pasa por Terraform ni por el código. |
| **SES** | Correo de alertas de stock bajo | La app lo usa con un rol propio que solo permite enviar desde el remitente configurado. La cuenta sigue en el *sandbox* de SES: solo entrega a direcciones verificadas (hoy, la del operador) y hasta 200 correos al día. |
| **CloudWatch** | Logs JSON de la app y de Caddy, métricas del agente, 11 alarmas y un tablero | Un solo lugar para ver el estado y recibir avisos. |
| **Lambda + EventBridge Scheduler** | Chequeo externo de `/api/health` cada 5 minutos | Mide la disponibilidad desde fuera del servidor, como la vería un usuario. |
| **SNS** | Envío de alarmas y hallazgos de GuardDuty por correo | Un tema y una suscripción; sin costo a este volumen. |
| **GuardDuty** | Detección de amenazas (CloudTrail, flujos de VPC, DNS e inicios de sesión de RDS) | Avisa de accesos sospechosos o de credenciales usadas desde fuera. Las protecciones de pago adicionales están apagadas. |
| **CloudTrail** | Auditoría de todas las llamadas a la API | Trail multirregión con validación de integridad, en un bucket propio con retención de 365 días. |
| **IAM + OIDC** | GitHub Actions entra a AWS sin llaves guardadas | El rol solo lo puede asumir el workflow `deploy.yml` de `main` en el ambiente `produccion`. |
| **AWS Budgets** | Presupuesto `limite-mensual-5usd` | Avisos por correo al 20 % y al 100 % del gasto real y al 100 % del pronóstico. |

El detalle completo, las alarmas y el diagrama de red están en [`docs/aws/ARQUITECTURA.md`](docs/aws/ARQUITECTURA.md).

---

## Despliegue continuo

[`.github/workflows/deploy.yml`](.github/workflows/deploy.yml) corre en cada push y pull request a `main`. Si un cambio solo toca `*.md` o `docs/`, no se despliega. Las acciones de terceros están fijadas a un SHA de commit.

> **Primer despliegue automático: 9 de diciembre de 2026, con éxito.** La ejecución [48289963467](https://github.com/JovanySk/inventrack/actions/runs/48289963467) del commit `f29edec` pasó los tres jobs (**Pruebas y build**, **Validar Terraform** y **Desplegar en AWS**): asumió el rol por OIDC, subió la imagen a ECR, verificó `deploy/` en S3, desplegó por SSM y pasó la prueba de humo. Esa es la versión que corre hoy en producción. El rollback automático también se forzó en producción el mismo día (ver [Pruebas de operación realizadas](#pruebas-de-operación-realizadas)).
>
> **Lección del paso OIDC.** Las dos ejecuciones anteriores ([48288737175](https://github.com/JovanySk/inventrack/actions/runs/48288737175) y [48289278112](https://github.com/JovanySk/inventrack/actions/runs/48289278112)) fallaron al asumir el rol, por dos razones: (a) la política de confianza tenía una condición sobre `job_workflow_ref`, que STS no evalúa en los tokens de GitHub (solo `aud` y `sub`), así que se quitó y la restricción a `main` quedó en la regla de ramas del ambiente `produccion`; (b) el repositorio usa el claim `sub` **inmutable** de GitHub (`repo:JovanySk@<id>/inventrack@<id>:environment:produccion`), no el formato `repo:JovanySk/inventrack:...` que muestran casi todos los ejemplos, y la política se ajustó a ese formato con la variable `github_oidc_sub_prefix` de [`infra/variables.tf`](infra/variables.tf). Antes de escribir la política conviene consultar el formato real con `gh api repos/OWNER/REPO/actions/oidc/customization/sub`.

```mermaid
sequenceDiagram
    autonumber
    actor Dev as Desarrollador
    participant GH as GitHub Actions
    participant STS as AWS STS (OIDC)
    participant ECR as Amazon ECR
    participant S3 as S3 (deploy/)
    participant SSM as SSM Run Command
    participant EC2 as EC2 · deploy.sh
    participant RDS as RDS

    Dev->>GH: push a main
    par Pruebas y build
        GH->>GH: npm ci · npm test (127 pruebas) · npm run build
    and Validar Terraform
        GH->>GH: terraform fmt -check · init · validate
    end
    GH->>STS: token OIDC (sub inmutable del repo, ambiente produccion)
    STS-->>GH: credenciales temporales (1 h máx.)
    GH->>ECR: docker build y push con tag = SHA de 40 caracteres
    ECR-->>ECR: escaneo de vulnerabilidades al subir
    GH->>S3: compara el MD5 de deploy/* con el commit
    Note over GH,S3: si difieren, se detiene: esos archivos solo los sube Terraform
    GH->>SSM: send-command inventrack-desplegar tag=SHA
    SSM->>EC2: /opt/inventrack/deploy.sh SHA (único comando permitido)
    EC2->>RDS: db-init.sh: esquema, migraciones idempotentes, permisos mínimos
    EC2->>EC2: app-credenciales.sh: credenciales temporales solo de SES
    EC2->>EC2: docker compose pull y up (límites de 300 s y 150 s)
    loop hasta 2 minutos
        EC2->>EC2: ¿contenedor healthy? (/api/health)
    end
    alt saludable
        EC2->>SSM: guarda /inventrack/image_tag = SHA
    else no saludable
        EC2->>EC2: rollback: imagen anterior + compose.yml y Caddyfile anteriores
    end
    SSM-->>GH: estado final (salida completa en CloudWatch /inventrack/despliegues)
    GH->>EC2: prueba de humo desde internet: GET /api/health = ok
```

Puntos clave:

- **Sin llaves de AWS en GitHub.** La política de confianza del rol `inventrack-github-deploy` exige `aud = sts.amazonaws.com` y el `sub` **inmutable** del repositorio, `repo:JovanySk@<id>/inventrack@<id>:environment:produccion` ([`infra/cicd.tf`](infra/cicd.tf)): con los identificadores numéricos, un repo borrado y recreado con el mismo nombre no hereda el acceso. El ambiente `produccion` de GitHub solo acepta despliegues desde `main`.
- **El servidor solo acepta un comando.** El documento SSM `inventrack-desplegar` ejecuta `deploy.sh` con un parámetro que debe cumplir `^[0-9a-f]{40}$`. No hay forma de inyectar otro comando.
- **GitHub no puede escribir scripts que corren como root.** Solo Terraform sube los archivos de `deploy/`; el workflow verifica que S3 coincida con el commit.
- **Rollback automático**, probado en producción el 9 de diciembre de 2026 con una imagen rota a propósito: regresó solo a la versión anterior en 45 s ([postmortem](docs/aws/POSTMORTEM-simulacro-2026-12-09.md#simulacro-2-despliegue-de-una-imagen-rota-y-rollback-automático)). Si la versión nueva no queda saludable en 2 minutos, [`deploy/deploy.sh`](deploy/deploy.sh) regresa a la imagen y la configuración anteriores. Las migraciones corren antes de tocar los contenedores: si fallan, la versión actual sigue arriba.
- **Logs públicos limpios.** El log del workflow solo muestra las últimas 15 líneas de `log()`; la salida completa va a CloudWatch.

---

## Seguridad por capas

Esto es un resumen. El modelo de amenazas completo, con cada control y su archivo, está en [`docs/SEGURIDAD.md`](docs/SEGURIDAD.md).

| Capa | Controles |
|---|---|
| Red | VPC propia; solo los puertos 80 y 443 abiertos; sin puerto 22; RDS en subredes privadas, accesible solo desde el grupo de seguridad web; grupo por defecto sin reglas. |
| Borde | HTTPS con HSTS; CSP, `X-Frame-Options: DENY`, `nosniff`, `Referrer-Policy`, `Permissions-Policy` y COOP desde Caddy; cuerpo de petición limitado a 2 MB (3 MB para XML). |
| Aplicación | JWT en cookie `httpOnly`, `SameSite=Lax` y `Secure`; tabla de permisos por ruta y método que deniega por defecto; límite de peticiones por IP; freno de login por IP y por IP+correo; bcrypt, con un hash ficticio para que el tiempo de respuesta no revele si el correo existe; consultas parametrizadas (Drizzle). |
| Contenedores | Sistema de archivos de solo lectura, usuario sin privilegios, `cap_drop: ALL`, `no-new-privileges` y límites de memoria. Ningún contenedor llega a IMDS (hop limit 1 + regla de iptables). |
| Identidad | Un rol por función: servidor, app (solo SES), GitHub (subir a ECR, ejecutar un único documento SSM, leer `deploy/*` en S3 y consultar el resultado del comando) y Lambda (solo su métrica). El rol del servidor también lleva las políticas administradas de SSM y del agente de CloudWatch, que son más amplias (ver [SEGURIDAD](docs/SEGURIDAD.md#límites-conocidos)). El usuario de BD de la app no tiene permisos de DDL. |
| Secretos | SSM SecureString y Secrets Manager; un `.env` con permisos 600 que se genera en cada despliegue; nada en git ni en la imagen. |
| Cuenta | GuardDuty con avisos a SNS, CloudTrail multirregión con validación de integridad, IAM Access Analyzer, bloqueo de acceso público a S3 en toda la cuenta y cifrado EBS por defecto. |

**Límites conocidos** (detallados en SEGURIDAD.md): la CSP todavía permite `'unsafe-inline'` en scripts, el límite de peticiones vive en la memoria de una sola instancia, no hay WAF, el dominio es `sslip.io` y SES sigue en *sandbox*. El escaneo de ECR informa, pero todavía no detiene el pipeline; la imagen en producción (`f29edec`, `node:22-alpine` con `apk upgrade`) tiene 0 hallazgos en el escaneo básico.

---

## Observabilidad

Las imágenes se generaron con consultas de solo lectura a la API de AWS (CloudWatch, EC2, RDS, ECR, SSM, GuardDuty, CloudTrail y Budgets) el 9 de diciembre de 2026. Las horas son del centro de México (UTC-6), salvo donde se indica UTC.

| | |
|---|---|
| ![Disponibilidad y latencia](docs/screenshots/aws/01-disponibilidad-latencia.png) | ![EC2: CPU, memoria y disco](docs/screenshots/aws/02-ec2-cpu-memoria-disco.png) |
| **Disponibilidad y latencia** de 05:00 a 05:45 (11:00 a 11:45 UTC), medidas por la Lambda desde fuera cada 5 minutos. La franja roja es el [simulacro de caída](docs/aws/POSTMORTEM-simulacro-2026-12-09.md) (05:29 a 05:38): `Disponible` bajó a 0 en dos mediciones y volvió a 1 tras el redespliegue. La línea morada marca el simulacro de rollback (05:23), que duró ~25 s y no alcanzó a verse en la medición cada 5 minutos. La línea azul solo muestra la latencia de respuestas reales. | **Servidor**: memoria entre 31 % y 39.5 % y disco entre 16.7 % y 19.3 %. El pico de CPU de 38.6 % (04:00–04:05) fue el arranque del servidor (instalación de paquetes con `dnf`); el despliegue de las 04:30 llegó a 28.1 %, y en reposo la CPU está entre 1 % y 2 %. La línea roja es el umbral de alarma de 80 %. |
| ![RDS](docs/screenshots/aws/03-rds.png) | ![Alarmas](docs/screenshots/aws/04-alarmas.png) |
| **Base de datos**: CPU promedio de 10.6 % (el pico de 42.7 % fue al crear la base; después se mantuvo en 5–6 %), hasta 9 conexiones durante el despliegue y unos 19 GiB libres de 20. | **Las 11 alarmas en estado OK**, con su métrica, condición y último cambio. |

<p align="center">
  <img src="docs/screenshots/aws/05-recursos.png" alt="Inventario de recursos de AWS de InvenTrack" width="900"><br>
  <sub><b>Inventario de recursos</b> (consultado a las 05:46, 11:46 UTC): EC2, RDS, S3, ECR con la versión en producción (<code>f29edec</code>, leída de <code>/inventrack/image_tag</code>) y su escaneo básico con 0 hallazgos, GuardDuty sin hallazgos, CloudTrail, monitoreo y presupuesto. Los buckets se muestran como <code>inventrack-&lt;cuenta&gt;</code>, igual que en el resto de la documentación; el ID de la cuenta no es un secreto y aparece en el backend de <a href="infra/versions.tf"><code>infra/versions.tf</code></a>.</sub>
</p>

<p align="center">
  <img src="docs/screenshots/aws/06-simulacro-alarma.png" alt="Métrica Disponible y umbral de la alarma inventrack-sitio-caido durante el simulacro de caída" width="900"><br>
  <sub><b>Simulacro de caída, en hora UTC</b>: métrica <code>Disponible</code> contra el umbral de la alarma <code>inventrack-sitio-caido</code> (&lt; 1 en 2 periodos de 5 min). Contenedor detenido a las 11:29:28, alarma y correo a las 11:36:40, redespliegue correcto a las 11:38:07 y regreso a OK con correo de recuperación a las 11:41:40. Detalle en el <a href="docs/aws/POSTMORTEM-simulacro-2026-12-09.md">postmortem</a>.</sub>
</p>

Qué se mide y cómo llegan los avisos:

- **Logs**: la app escribe JSON con pino (`requestId`, ruta, estado, milisegundos y versión) y Caddy también registra en JSON. Ambos van a CloudWatch Logs con el driver `awslogs`. Cada respuesta lleva la cabecera `X-Request-Id`.
- **Métricas propias** (espacio `InvenTrack`): `Disponible`, `LatenciaMs`, `ErroresApp`, `Respuestas5xx` y `HorasDesdeUltimoRespaldo`.
- **Alarmas** (11, todas avisan por SNS al correo): sitio caído, errores de la app, CPU, memoria y disco del servidor, falla de hardware (recupera la instancia), falla de instancia (la reinicia), CPU y espacio de RDS, créditos de CPU de RDS cobrados y respaldo fallido. Cada descripción enlaza a su procedimiento en el [RUNBOOK](docs/aws/RUNBOOK.md).
- **Tablero** `inventrack-operacion`: disponibilidad a 30 días, latencia, servidor, base de datos, errores y estado de las alarmas.

---

## Respaldos y recuperación

| Capa | Qué | Retención |
|---|---|---|
| RDS automático | Snapshot diario y recuperación a un punto en el tiempo; ventana a las 02:00, hora de México | 7 días |
| `pg_dump` lógico | [`deploy/backup.sh`](deploy/backup.sh) cada día a las 03:30, hora de México (timer de systemd), en formato custom comprimido, hacia `s3://inventrack-<cuenta>/backups/diarios/` | 30 días, más 30 días para las versiones anteriores |
| Snapshot final | Si se borrara la instancia RDS (tiene protección contra borrado), queda `inventrack-db-final` | Manual |

- **Un respaldo solo cuenta si se probó restaurarlo.** [`deploy/restore.sh`](deploy/restore.sh) descarga el respaldo más reciente (o el que se indique), lo restaura en una base temporal, cuenta las filas de `productos`, `categorias`, `movimientos_inventario` y `usuarios` y borra la base temporal.
- **Restauración probada en producción el 9 de diciembre de 2026 a las 11:08 UTC** (05:08, hora de México) con `restore.sh` por SSM: el respaldo `inventrack-20261209T103418Z.dump` (66 KB, lanzado a mano durante la puesta en marcha) se restauró en una base temporal con **52** productos, **7** categorías, **1010** movimientos de inventario y **3** usuarios, y la base temporal se eliminó al terminar.
- **Alarma de respaldo.** Cada hora el servidor publica `HorasDesdeUltimoRespaldo`, y si pasan más de 26 horas sin un respaldo exitoso llega un correo. En un servidor nuevo las horas se cuentan desde la marca de instalación `/var/lib/inventrack/instalado`: así la alarma no salta en falso el primer día, pero sí salta si nunca hay un respaldo.
- **Recuperación de la instancia**: las alarmas de status check recuperan o reinician la instancia EC2 solas, y Docker vuelve a levantar los contenedores con `restart: unless-stopped`.

---

## Pruebas de operación realizadas

Controles ejercitados en producción el 9 de diciembre de 2026 (horas en UTC; México centro = UTC-6). El detalle de los dos simulacros de falla está en el [postmortem](docs/aws/POSTMORTEM-simulacro-2026-12-09.md).

| Prueba | Fecha y hora (UTC) | Resultado |
|---|---|---|
| Despliegue automático desde GitHub (OIDC → ECR → SSM → prueba de humo) | 9 dic 2026 | Correcto: ejecución [48289963467](https://github.com/JovanySk/inventrack/actions/runs/48289963467), commit `f29edec`, los tres jobs en verde. Las dos ejecuciones previas fallaron en OIDC y se corrigió la política de confianza (ver [Despliegue continuo](#despliegue-continuo)). |
| Rollback automático forzado con una imagen rota | 9 dic 2026, 11:23:49 | Correcto: `deploy.sh` detectó la falla a los 13 s y regresó a `f29edec` (imagen y configuración) a las 11:24:34; ~25 s sin servicio y `/inventrack/image_tag` sin cambios. [Postmortem](docs/aws/POSTMORTEM-simulacro-2026-12-09.md#simulacro-2-despliegue-de-una-imagen-rota-y-rollback-automático) |
| Caída simulada del sitio, con alarma y correo | 9 dic 2026, 11:29:28 | Correcto: alarma `inventrack-sitio-caido` en ALARM a las 11:36:40 (~7 min 12 s), correo entregado por SNS, servicio restablecido con el RUNBOOK a las 11:38:07 y correo de recuperación a las 11:41:40. ~8 min 40 s sin servicio. [Postmortem](docs/aws/POSTMORTEM-simulacro-2026-12-09.md#simulacro-1-sitio-caído) |
| Restauración de respaldo | 9 dic 2026, 11:08 | Correcto: `inventrack-20261209T103418Z.dump` restaurado en una base temporal (52 productos, 7 categorías, 1010 movimientos, 3 usuarios); base temporal eliminada. |
| Escaneo de la imagen en ECR | 9 dic 2026, 11:22 | Correcto: la imagen `f29edec` (`node:22-alpine` con `apk upgrade`) tiene 0 hallazgos en el escaneo básico; la anterior (`be7532f`, Node 20) tenía 64 (6 CRITICAL, 36 HIGH, 20 MEDIUM, 2 LOW). |
| Rechazo de las contraseñas de desarrollo | 9 dic 2026 | Correcto: `admin@inventrack.com` con la contraseña de desarrollo es rechazado en producción (redirección a `/login?e=credentials`). |

---

## Costos

El estimado con precios de lista es de unos **28–32 USD al mes** con todo encendido. EC2, RDS e IPv4 pública son casi todo; GuardDuty agregaría unos 1–3 USD al terminar su prueba de 30 días y el resto son centavos. Hoy lo cubren créditos de AWS. El presupuesto `limite-mensual-5usd` avisa al 20 % y al 100 % del gasto real y al 100 % del pronóstico. El desglose por servicio, lo que cubre la capa gratuita y una alternativa mínima de unos 5–7 USD para un negocio pequeño están en [`docs/COSTOS.md`](docs/COSTOS.md).

---

## Galería: la app en producción

Capturas tomadas el 9 de diciembre de 2026 en https://inventrack.3.130.221.112.sslip.io con la cuenta demo, en escritorio (1440x900) y en iPhone (390x844). La de Alertas se retocó: el sitio en vivo muestra a la cuenta demo el destinatario enmascarado (inicial y dominio), y en la imagen se reemplazó por `[correo del proveedor oculto]`.

| | |
|---|---|
| ![Login](docs/screenshots/produccion/01-login.png) | ![Resumen](docs/screenshots/produccion/02-resumen.png) |
| **Login**: contadores en vivo (52 productos, 7 pasillos, 931 movimientos) y acceso de un clic solo para la cuenta de consulta. | **Resumen**: valor del inventario ($168,757), productos bajo el mínimo, movimientos de 30 días, carrusel y cinta de productos. |
| ![Productos](docs/screenshots/produccion/03-productos.png) | ![Movimientos](docs/screenshots/produccion/04-movimientos.png) |
| **Productos**: filtros por pasillo y por estado, orden y etiquetas AGOTADO, CRÍTICO y BAJO. | **Movimientos**: entradas y salidas con la existencia antes y después y el motivo. |
| ![Alertas](docs/screenshots/produccion/05-alertas.png) | ![Pasillos](docs/screenshots/produccion/06-pasillos.png) |
| **Alertas**: 8 productos por surtir y vista previa del correo al proveedor por Amazon SES. | **Pasillos**: los 7 pasillos con el aviso de rol de solo lectura. |
| ![Ayuda](docs/screenshots/produccion/07-ayuda.png) | ![Health check](docs/screenshots/produccion/10-api-health.png) |
| **Ayuda**: guía rápida, roles, atajos y preguntas frecuentes. | **`/api/health`**: salida real de `curl` (HTTP 200, `status: ok`, `db: ok`). |

<p align="center">
  <img src="docs/screenshots/produccion/08-movil-resumen.png" alt="Resumen en iPhone" width="260">
  <img src="docs/screenshots/produccion/09-movil-productos.png" alt="Productos en iPhone" width="260">
</p>

### Galería histórica (desarrollo local)

Capturas del rediseño, tomadas en local con la cuenta de administrador antes del despliegue en AWS. Incluyen pantallas que la cuenta demo no ve, como usuarios, registrar movimiento e importar XML.

<p align="center"><img src="docs/screenshots/app/carrusel.gif" alt="Carrusel del resumen y cinta de productos en movimiento" width="900"></p>

| | |
|---|---|
| ![Resumen](docs/screenshots/app/02-dashboard.png) | ![Productos](docs/screenshots/app/03-productos.png) |
| **Resumen**: carrusel con datos reales, KPIs, pasillos, productos por surtir con pestañas, entradas y salidas de 30 días y ticket de últimos movimientos | **Productos**: pasillos con foto como filtro, estado (todos, stock bajo, agotados), orden, tarjetas con barra de disponibilidad y paginación |
| ![Alertas](docs/screenshots/app/04-alertas.png) | ![Login](docs/screenshots/app/01-login.png) |
| **Alertas**: resumen por urgencia, pedido sugerido y costo por producto, vista previa del correo al proveedor | **Login** en local, con acceso de un clic a las cuentas de demostración |
| ![Carrusel 2](docs/screenshots/app/02-carrusel-2.png) | ![Carrusel 3](docs/screenshots/app/02-carrusel-3.png) |
| Diapositiva **Reabastecer hoy**: el producto más urgente con su pedido sugerido | Diapositiva **Lo más vendido del mes**: más unidades de salida en 30 días |
| ![Movimientos](docs/screenshots/app/05-movimientos.png) | ![Pasillos](docs/screenshots/app/06-pasillos.png) |
| **Movimientos**: historial con filtros por tipo | **Pasillos**: categorías con foto y número de productos |
| ![Importar XML](docs/screenshots/app/07-importar-xml.png) | ![Registrar movimiento](docs/screenshots/app/10-registrar-movimiento.png) |
| **Importar XML** y exportación del inventario | **Registrar movimiento** con vista previa de la existencia resultante |
| ![Ayuda](docs/screenshots/app/ayuda.png) | ![Usuarios](docs/screenshots/app/11-usuarios.png) |
| **Ayuda**: guía rápida, niveles de existencia, movimientos, XML, roles y permisos, atajos de teclado y preguntas frecuentes | **Usuarios**: cuentas y roles (solo administradores) |

<p align="center"><img src="docs/screenshots/app/footer.png" alt="Pie de página con columnas de enlaces, redes y créditos" width="900"></p>
<p align="center"><sub><b>Pie de página</b> de todas las páginas internas: franja de seguridad, columnas Inventario, Herramientas, Cuenta y Ayuda, redes sociales (próximamente) y créditos.</sub></p>

<p align="center">
  <img src="docs/screenshots/app/08-movil-resumen.png" alt="Resumen en móvil" width="240">
  <img src="docs/screenshots/app/09-movil-productos.png" alt="Productos en móvil" width="240">
  <img src="docs/screenshots/app/12-movil-login.png" alt="Login en móvil" width="240">
</p>

### Diseño

El rediseño sigue un archivo de Figma con un tema de bodega de ferretería:

- **Tipografía**: Barlow Condensed (títulos, cifras y precios) y Barlow (texto), autoalojadas con `@fontsource` porque la CSP no permite CDNs de fuentes. JetBrains Mono solo en el ticket de movimientos.
- **Color**: un solo acento amarillo `#FFC72C`, tinta `#141414`, fondo concreto `#F2F1ED` y acero `#5B6470` para el texto secundario. Rojo `#D7261E` solo para agotado o crítico y verde `#1F8A4C` solo para bien surtido.
- **Movimiento** (respeta `prefers-reduced-motion`): carrusel de 3 diapositivas, cinta de productos en bucle, barras de disponibilidad con IntersectionObserver y KPIs que cuentan hasta su valor.
- **Fotos**: `public/img/productos/*.webp`, generadas con `node scripts/optimize-images.mjs` desde `assets/img-src/`. Cada producto del catálogo demo tiene su foto, asignada por SKU en `db/demo-seed.sql`. El origen y la licencia de cada una están en [`docs/CREDITS.md`](docs/CREDITS.md).

---

## Funcionalidades

| Módulo | Características |
|---|---|
| Resumen | Carrusel con datos reales (totales, reabastecer hoy, más vendido), KPIs, pasillos, productos por surtir, gráfica de entradas y salidas, ticket de movimientos y tipo de cambio USD/MXN |
| Productos | CRUD con foto del catálogo, búsqueda desde el encabezado, filtros por pasillo y estado, orden, paginación y registro de movimientos |
| Pasillos | CRUD de categorías con contador de productos |
| Movimientos | Historial completo con filtros por tipo; un trigger impide que la existencia quede negativa |
| XML | Exportación con resumen estadístico e importación masiva (máximo 2 MB) |
| Alertas | Lista por urgencia con pedido sugerido y costo; correo al proveedor por SES, Resend o modo registro |
| Usuarios | Registro con confirmación por correo y aprobación, roles y permisos (solo administradores). En producción, mientras SES siga en *sandbox*, el correo de confirmación solo llega a direcciones verificadas, así que el registro público no funciona para visitantes. |

### Roles

| Rol | Permisos |
|---|---|
| `admin` | Todo: productos (incluido borrar), movimientos y usuarios |
| `empleado` | Ver, crear y editar productos y registrar movimientos; no puede borrar ni administrar usuarios |
| `demo` | Solo lectura de productos y movimientos (la cuenta pública de producción) |

### Base de datos

PostgreSQL 16 con las extensiones `pgcrypto` y `citext`. El esquema está en [`db/init.sql`](db/init.sql) y las migraciones idempotentes en [`db/migrations/`](db/migrations/).

```
roles ─┬─ permisos_rol ─ permisos        categorias ─┐
       └─ usuarios                                   │
                                          productos ─┴─ movimientos_inventario
registros_auditoria (usuario, acción, entidad, valores antes y después, IP)
```

Triggers: fecha de actualización de productos, validación de la existencia en cada movimiento y borrado lógico de productos y usuarios.

### Formato XML

```xml
<?xml version="1.0" encoding="UTF-8"?>
<inventario version="1.0" generado="ISO-8601" empresa="...">
  <productos>
    <producto>
      <id>1</id>
      <nombre>Laptop Dell XPS 13</nombre>
      <sku>ELEC-001</sku>
      <categoria>Electrónica</categoria>
      <precio>15999.99</precio>
      <stock>8</stock>
      <stockMinimo>3</stockMinimo>
      <unidad>pza</unidad>
      <fechaCreacion>2024-04-22T...</fechaCreacion>
    </producto>
  </productos>
  <resumen>
    <totalProductos>12</totalProductos>
    <valorTotal>185430.50</valorTotal>
    <stockBajo>3</stockBajo>
  </resumen>
</inventario>
```

---

## Desarrollo local

Requisitos: Docker Desktop y Node 20+. Postgres corre en Docker y la app en el host, que consume menos RAM que levantar todo con Compose.

```bash
# 1. Base de datos (crea esquema, roles y usuarios de desarrollo desde db/init.sql)
docker compose up -d db

# 2. Datos de demostración: 52 productos con foto, 7 pasillos,
#    ~1,000 movimientos de los últimos 30 días y 8 productos bajo su mínimo (1 agotado)
docker compose exec -T db psql -U inventario -d inventario_db < db/demo-seed.sql

# 3. Variables locales (valores desechables, solo para desarrollo)
cat > .env <<'ENV'
DATABASE_URL=postgres://inventario:secret123@localhost:5432/inventario_db
JWT_SECRET=cambia-esto-en-local
ALERT_EMAIL=compras@ejemplo.test
APP_URL=http://localhost:3000
ENV

# 4. App
npm ci
set -a && . ./.env && set +a
npm run dev        # http://localhost:3000
```

Cuentas de desarrollo local: `admin@inventrack.com` / `admin123`, `empleado@inventrack.com` / `empleado123` y `demo@inventrack.com` / `demo123`. **`admin123` y `empleado123` solo existen en local**: en producción, [`deploy/db-init.sh`](deploy/db-init.sh) las reemplaza en cada despliegue por contraseñas aleatorias guardadas en SSM (verificado el 9 de diciembre de 2026: `admin@inventrack.com` con `admin123` es rechazado en producción). El botón de acceso rápido de Administrador solo aparece con `npm run dev` (o con `SHOW_ADMIN_DEMO=true`).

**Correo en modo registro.** Sin `RESEND_API_KEY` (o con `EMAIL_MODE=log`) no se envía nada: las alertas se escriben en la consola. La página **Alertas** muestra la vista previa exacta del correo.

**Todo en Docker** (app, base y pgAdmin en `localhost:5050`): `docker compose up --build`. La imagen corre con `NODE_ENV=production`, así que el `JWT_SECRET` de `.env` debe tener al menos 32 caracteres ([`src/lib/jwtSecret.ts`](src/lib/jwtSecret.ts)). Las credenciales de pgAdmin y Postgres de [`docker-compose.yml`](docker-compose.yml) son solo para local.

Para limpiar: `docker compose down -v`.

> **Producción no usa `docker-compose.yml` ni `docker-compose.prod.yml`.** El segundo es un archivo antiguo de la primera versión (publicaba el puerto 80 sin HTTPS) y se conserva solo como referencia. Producción usa [`deploy/compose.yml`](deploy/compose.yml) (Caddy + app endurecida), que Terraform sube a S3 y [`deploy/deploy.sh`](deploy/deploy.sh) levanta en el servidor.

### Infraestructura (reproducir el entorno)

```bash
cd infra
cp terraform.tfvars.example terraform.tfvars    # correo de alertas
terraform init
terraform plan -out plan.tfplan && terraform apply plan.tfplan
```

Antes del primer `init` hay que crear una sola vez el bucket del estado (`inventrack-tfstate-<cuenta>`) y ajustar su nombre en [`infra/versions.tf`](infra/versions.tf); los comandos están en [`docs/aws/ARQUITECTURA.md`](docs/aws/ARQUITECTURA.md#cómo-reproducirla). Después hay que confirmar por correo las suscripciones de SNS y SES, crear el ambiente `produccion` de GitHub con sus variables `AWS_DEPLOY_ROLE_ARN`, `ECR_REPOSITORY`, `INSTANCE_ID` y `APP_URL` (salen de Terraform y no son secretos) y hacer push a `main`.

---

## Pruebas

```bash
npm test     # vitest run
```

**127 pruebas en 14 archivos, todas pasan** (vitest 1.6, ejecutadas el 9 de diciembre de 2026). Cubren la lógica de seguridad y de negocio que no depende de la base de datos:

| Archivo | Qué prueba |
|---|---|
| `src/lib/permissions.test.ts` (30) | Tabla de permisos por ruta y método, rutas codificadas o con barras extra, páginas protegidas y atajo de assets |
| `src/lib/catalog.test.ts` (19) | Niveles de existencia, pedido sugerido, fotos y carrusel |
| `src/lib/http.test.ts` (17) | IP real detrás del proxy, `requestId`, errores 500 sin detalles internos y SKU duplicado |
| `src/lib/email.test.ts` (13) | Modos de correo, remitente, envío por SES sin llaves y enmascarado de correos |
| `src/lib/exchangeRate.test.ts` (11) | Tipo de cambio: validación de la respuesta, caché de una hora y respaldo ante fallas |
| `src/lib/validation.test.ts` (7) | Validación de productos y correos |
| `src/lib/jwtSecret.test.ts` (6) | En producción, la clave del JWT falla en cerrado |
| `src/lib/footer.test.ts` (5) | El pie solo enlaza a páginas que existen |
| `src/lib/rateLimit.test.ts` (4), `loginThrottle.test.ts` (4) | Límite por ventana y freno de login por IP e IP+correo |
| `src/db/ssl.test.ts` (4) | Configuración TLS de la conexión a PostgreSQL |
| `src/lib/healthCache.test.ts` (3) | Caché y deduplicación del chequeo de salud |
| `src/lib/cards.test.ts` (2), `seed-photos.test.ts` (2) | Tarjetas de producto y fotos del catálogo demo |

En CI también se valida Terraform (`fmt -check` y `validate`) y se compila la app (`npm run build`).

---

## Estructura del repositorio

```
inventrack/
├── .github/workflows/deploy.yml   ← CI/CD: pruebas, Terraform, build, ECR, SSM, prueba de humo
├── infra/                         ← Terraform (producción en AWS)
│   ├── network.tf                 ← VPC, subredes, grupos de seguridad
│   ├── compute.tf                 ← EC2, roles IAM del servidor y de la app, parámetros SSM
│   ├── database.tf                ← RDS, grupo de parámetros, secretos de la app
│   ├── storage.tf                 ← ECR, bucket de respaldos y archivos de deploy
│   ├── monitoring.tf              ← SNS, SES, logs, filtros de métricas, 11 alarmas, tablero
│   ├── uptime.tf + lambda/        ← Lambda de disponibilidad y su horario
│   ├── security.tf                ← CloudTrail, GuardDuty, Access Analyzer, políticas de cuenta
│   ├── cicd.tf                    ← OIDC de GitHub, rol de despliegue, documento SSM
│   └── templates/bootstrap.sh.tftpl ← Arranque del servidor (Docker, agente, timers)
├── deploy/                        ← Lo que corre en el servidor (Terraform lo sube a S3)
│   ├── compose.yml                ← Caddy + app endurecida (producción)
│   ├── Caddyfile                  ← HTTPS y cabeceras de seguridad
│   ├── deploy.sh                  ← Despliegue con chequeo de salud y rollback
│   ├── db-init.sh                 ← Esquema, migraciones, usuario de BD con permisos mínimos
│   ├── app-credenciales.sh        ← Credenciales temporales solo de SES para la app
│   ├── host-hardening.sh          ← Guardia de IMDS, parches, verificación de docker compose
│   ├── backup.sh / restore.sh     ← Respaldo diario a S3 y prueba de restauración
│   ├── cwagent.json               ← Agente de CloudWatch
│   └── lib.sh                     ← Funciones comunes
├── Dockerfile                     ← Imagen multi-etapa, usuario node, HEALTHCHECK
├── docker-compose.yml             ← Desarrollo local (app, Postgres, pgAdmin)
├── docker-compose.prod.yml        ← Antiguo; no se usa en producción
├── db/
│   ├── init.sql                   ← Esquema, roles, permisos, triggers, usuarios de desarrollo
│   ├── demo-seed.sql              ← Catálogo de demostración con fotos
│   └── migrations/                ← Cambios de esquema idempotentes
├── docs/
│   ├── SEGURIDAD.md · COSTOS.md · CREDITS.md
│   ├── aws/                       ← ARQUITECTURA, RUNBOOK, PRODUCCION_APP, POSTMORTEM
│   └── screenshots/
│       ├── produccion/            ← La app en producción (9 dic 2026)
│       ├── aws/                   ← Métricas, alarmas y recursos de AWS
│       └── app/                   ← Galería histórica en local
└── src/
    ├── middleware.ts              ← Request ID, rate limit, JWT, autorización, logs de acceso
    ├── db/                        ← Esquema Drizzle, conexión y TLS
    ├── lib/                       ← Permisos, límites, correo, XML, catálogo, logger (con pruebas)
    ├── layouts/ · components/     ← Encabezado, navegación, cinta de productos, pie
    └── pages/                     ← Páginas Astro y API REST (/api/products, /movements, /xml, /alerts, /health…)
```

---

## Documentación relacionada

| Documento | Contenido |
|---|---|
| [`docs/aws/ARQUITECTURA.md`](docs/aws/ARQUITECTURA.md) | Diagrama, componentes, alarmas y cómo reproducir la infraestructura |
| [`docs/aws/RUNBOOK.md`](docs/aws/RUNBOOK.md) | Procedimiento para cada alarma, hallazgos de GuardDuty, rollback y restauración |
| [`docs/aws/POSTMORTEM-simulacro-2026-12-09.md`](docs/aws/POSTMORTEM-simulacro-2026-12-09.md) | Postmortem sin culpables de los simulacros de caída y de rollback en producción |
| [`docs/aws/PRODUCCION_APP.md`](docs/aws/PRODUCCION_APP.md) | Imagen Docker, variables de entorno y cuentas en producción |
| [`docs/SEGURIDAD.md`](docs/SEGURIDAD.md) | Modelo de amenazas, controles por archivo, límites conocidos y cómo reportar una vulnerabilidad |
| [`docs/COSTOS.md`](docs/COSTOS.md) | Estimado mensual por servicio, presupuesto y alternativa mínima |
| [`docs/CREDITS.md`](docs/CREDITS.md) | Origen y licencia de las fotos |

---

## Decisiones y qué haría a mayor escala

La arquitectura actual prioriza un costo bajo y predecible sin renunciar a lo indispensable en producción: HTTPS, una base administrada y privada, respaldos diarios con un script de prueba de restauración, despliegue reproducible con rollback, roles separados con permisos acotados y alarmas. Nada de lo que sigue **está implementado**. Es el siguiente paso si hubiera usuarios reales con un SLA; hoy no se hace sobre todo por el costo, frente al tráfico de una demo.

| Hoy | A mayor escala | Por qué no se hizo todavía |
|---|---|---|
| Una instancia EC2 en una zona | **ALB + Auto Scaling Group** en dos zonas | El ALB cuesta unos 16 USD al mes más LCU, más que la instancia. Con una sola instancia, una falla de zona deja el sitio caído hasta recuperarla; las alarmas solo la recuperan o reinician solas ante fallas del host o del sistema operativo. |
| RDS en una zona | **RDS Multi-AZ** | Duplica el costo de la base. Hoy hay respaldos automáticos de 7 días, `pg_dump` diario y protección contra borrado. |
| Sin WAF; rate limit en la app | **AWS WAF** con reglas administradas y límite por IP | Unos 5 USD al mes por web ACL, más las reglas, y requiere ALB o CloudFront. |
| Caddy sirve todo | **CloudFront** delante: caché de estáticos, TLS en el borde y, con WAF, protección de capa 7 | Agrega configuración y costo que no hacen falta con este tráfico. |
| Docker Compose en EC2 | **ECS en Fargate** (o ECS en EC2) | Quita la administración del servidor, pero Fargate más ALB cuesta varias veces lo actual. Compose más SSM mantiene el despliegue simple y auditable. |
| `JWT_SECRET` y contraseña de la app fijas en SSM | **Rotación automática** en Secrets Manager (la contraseña maestra de RDS ya la administra AWS) | Cada secreto en Secrets Manager cuesta 0.40 USD al mes, y la rotación requiere una Lambda y reinicios coordinados. |
| Dominio `sslip.io` gratuito | **Dominio propio en Route 53** (zona alojada y registro) | Unos 0.50 USD al mes por la zona más el dominio (de 10 a 15 USD al año). Con dominio propio también se podría firmar el correo de SES con DKIM y quitar `sslip.io` de los límites conocidos. |
| Escaneo de ECR informativo | Detener el despliegue si hay hallazgos críticos | Hoy el escaneo informa, pero no detiene el pipeline. La imagen actual ya actualiza los paquetes de Alpine en cada build (`apk upgrade`) y tiene 0 hallazgos. |

---

*Autor: **Jovany Morales del Ángel** · 2026*
