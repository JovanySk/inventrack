# InvenTrack en AWS: arquitectura de producción

InvenTrack corre en AWS con infraestructura como código (Terraform), despliegue automático desde GitHub, base de datos administrada, respaldos probados, monitoreo con alarmas y acceso sin llaves permanentes.

## Diagrama

```mermaid
flowchart LR
    U[Usuario] -->|HTTPS 443| EIP[IP elástica]
    subgraph AWS["AWS us-east-2 (Ohio)"]
      subgraph VPC["VPC 10.20.0.0/16"]
        subgraph PUB["Subred pública"]
          EC2["EC2 t3.micro · Amazon Linux 2023<br/>Docker Compose: Caddy (HTTPS) + app Astro/Node"]
        end
        subgraph PRIV["Subredes privadas (sin internet)"]
          RDS[("RDS PostgreSQL 16<br/>cifrada · SSL obligatorio<br/>respaldos automáticos 7 días")]
        end
      end
      ECR[(ECR<br/>imágenes Docker)]
      S3[(S3<br/>respaldos diarios y archivos de deploy)]
      SM[Secrets Manager / Parameter Store]
      CW[CloudWatch<br/>métricas · logs · 10 alarmas · tablero]
      SNS[SNS] --> MAIL[Correo]
      SES[SES] --> MAIL
      L[Lambda de disponibilidad<br/>cada 5 min] -->|GET /api/health| EIP
    end
    EIP --> EC2
    EC2 -->|5432 SSL, solo desde el grupo web| RDS
    EC2 --> ECR & S3 & SM & CW & SES
    L --> CW
    CW --> SNS
    GH[GitHub Actions] -->|OIDC: credenciales temporales| ECR
    GH -->|SSM Run Command| EC2
```

## Componentes y por qué

| Componente | Decisión | Por qué |
|---|---|---|
| Red | VPC propia, subred pública para el servidor y privadas para la base | La base de datos no es alcanzable desde internet. Sin NAT Gateway: la base no necesita salir y así no hay costo extra. |
| Servidor | EC2 `t3.micro` con Amazon Linux 2023, disco cifrado, solo IMDSv2 | Elegible para capa gratuita. IMDSv2 protege las credenciales del rol contra ataques SSRF. |
| Acceso | **Sin SSH ni puerto 22**: administración con SSM Session Manager | No hay llaves que robar ni puertos expuestos. Todo queda auditado en CloudTrail. |
| App | Contenedor Docker de solo lectura, usuario no root, sin capacidades de Linux, límite de memoria | Si alguien explotara la app, tendría muy poco margen. |
| HTTPS | Caddy obtiene y renueva el certificado de Let's Encrypt automáticamente | Dominio gratuito `sslip.io` que apunta a la IP elástica. |
| Base de datos | RDS PostgreSQL 16, cifrada, SSL obligatorio (`rds.force_ssl`) con verificación del certificado | Respaldos automáticos, parches y recuperación los administra AWS. |
| Usuarios de BD | Maestro (contraseña en Secrets Manager, la genera RDS) y `inventrack_app` con solo lectura/escritura de datos | Mínimo privilegio: la app no puede borrar tablas ni crear usuarios. |
| Secretos | Secrets Manager y Parameter Store (SecureString); `.env` con permisos 600 generado en cada deploy | Ningún secreto vive en git, en la imagen ni en Terraform plano. |
| Imágenes | ECR con etiquetas inmutables, análisis de vulnerabilidades en cada push, se conservan 10 | Cada versión desplegada es trazable al commit exacto. |
| CI/CD | GitHub Actions: pruebas → build → push a ECR → deploy por SSM → prueba de humo | GitHub entra a AWS con **OIDC** (sin llaves) y solo desde el ambiente `produccion`. |
| Rollback | `deploy.sh` regresa sola a la versión anterior si la nueva no queda saludable en 2 min | Un mal cambio no deja el sitio caído. |
| Respaldos | RDS automáticos (7 días) + `pg_dump` diario a S3 (30 días, cifrado, versionado) + `restore.sh` para probar la restauración | Dos capas; un respaldo solo cuenta si se probó restaurarlo. |
| Monitoreo | Agente de CloudWatch (memoria, disco), logs JSON de la app y de Caddy, 10 alarmas, tablero | Me entero antes que el usuario. |
| Disponibilidad | Lambda cada 5 minutos pide `/api/health` desde fuera y publica disponibilidad y latencia | Mide el SLA como lo vive el usuario. |
| Recuperación | Alarmas que recuperan (falla de hardware) o reinician (sistema operativo colgado) la instancia solas | Autorreparación sin intervención. |
| Costos | Presupuesto con avisos en 1 USD, 5 USD y pronóstico | Control del gasto desde el primer día. |

## Alarmas

| Alarma | Condición | Acción |
|---|---|---|
| `inventrack-sitio-caido` | `/api/health` falla 2 veces seguidas | Correo |
| `inventrack-errores-app` | más de 5 errores en 5 min | Correo |
| `inventrack-ec2-cpu-alta` | CPU > 80 % por 15 min | Correo |
| `inventrack-ec2-memoria-alta` | memoria > 90 % por 10 min | Correo |
| `inventrack-ec2-disco-lleno` | disco > 80 % | Correo |
| `inventrack-ec2-falla-hardware` | falla del host de AWS | **Recupera la instancia** + correo |
| `inventrack-ec2-falla-instancia` | el sistema operativo no responde | **Reinicia la instancia** + correo |
| `inventrack-rds-cpu-alta` | CPU de la BD > 80 % por 15 min | Correo |
| `inventrack-rds-espacio-bajo` | menos de 2 GB libres | Correo |
| `inventrack-respaldo-fallido` | más de 26 h sin respaldo exitoso | Correo |

Cada alarma incluye el enlace a su procedimiento en el [RUNBOOK](RUNBOOK.md).

## Costo estimado

Alrededor de 25 USD al mes (EC2 ~7.6, RDS ~14, IP pública ~3.6, resto < 1), cubiertos por créditos de AWS. Para un negocio pequeño real usaría una sola instancia (o Lightsail) con respaldos a S3 por unos 5 USD al mes; esta arquitectura es la que usaría para un cliente con SLA.

## Cómo reproducirla

```bash
aws login                          # credenciales temporales, sin llaves
cd infra
cp terraform.tfvars.example terraform.tfvars   # poner el correo de alertas
terraform init && terraform plan -out plan.tfplan && terraform apply plan.tfplan
```

Después: confirmar los correos de SNS y SES, configurar las variables del ambiente `produccion` en GitHub (`AWS_DEPLOY_ROLE_ARN`, `ECR_REPOSITORY`, `INSTANCE_ID`, `APP_URL`) y hacer push a `main`.
