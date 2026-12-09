# Costos de InvenTrack en AWS

> **Todo lo de este documento son estimaciones** hechas con los precios de lista publicados por AWS para **us-east-2 (Ohio)**, bajo demanda, Linux, 730 horas al mes y sin impuestos. Los precios cambian: antes de decidir con estas cifras, compáralas con la [calculadora de AWS](https://calculator.aws/) y con la consola de facturación. Lo único medido es el gasto que registra el presupuesto (ver abajo).

## Estimado mensual por servicio

| Servicio | Recurso en InvenTrack | Precio de lista usado | Estimado al mes (USD) |
|---|---|---|---|
| EC2 | 1 × `t3.micro` (créditos `standard`, sin cargos por ráfaga) | 0.0104 USD/hora | 7.59 |
| EBS | 20 GB gp3 (disco raíz) | 0.08 USD/GB-mes | 1.60 |
| RDS PostgreSQL | 1 × `db.t4g.micro` Single-AZ | 0.016 USD/hora | 11.68 |
| RDS almacenamiento | 20 GB gp3 (sin autoescalado) | 0.115 USD/GB-mes | 2.30 |
| RDS respaldos automáticos | 7 días | Sin costo hasta el tamaño del almacenamiento provisionado | 0.00 |
| IPv4 pública | 1 IP elástica asociada | 0.005 USD/hora | 3.65 |
| Secrets Manager | 1 secreto (contraseña maestra de RDS) | 0.40 USD/secreto-mes + 0.05 USD por 10,000 llamadas | 0.40 |
| SSM Parameter Store, Session Manager, Run Command | Parámetros estándar y SecureString, sesiones y comandos | Sin costo (nivel estándar) | 0.00 |
| S3 | Respaldos diarios (30 días), archivos de deploy, logs de CloudTrail y estado de Terraform | 0.023 USD/GB-mes + peticiones | < 0.10 |
| ECR | Hasta 10 entradas del repositorio (la imagen desplegada, `f29edec`, pesa 122 MiB; las capas se comparten entre versiones) | 0.10 USD/GB-mes | ≤ 0.11 |
| CloudWatch alarmas | 11 alarmas estándar | 10 gratis; 0.10 USD por cada alarma adicional | 0.10 |
| CloudWatch métricas propias | Espacio `InvenTrack` (5) y agente (memoria, disco y swap con sus dimensiones) | 10 métricas gratis; 0.30 USD por métrica adicional | 0.00–0.90 |
| CloudWatch logs y tablero | App, Caddy, sistema, despliegues, RDS y Lambda; 1 tablero | 5 GB de ingesta gratis, después 0.50 USD/GB; 3 tableros gratis | < 0.20 |
| Lambda + EventBridge Scheduler | 8,640 invocaciones al mes de 128 MB | Dentro del nivel gratuito permanente (1 M de peticiones y 400,000 GB-s; 14 M de invocaciones del Scheduler) | 0.00 |
| SNS | Correos de alarmas | 1,000 notificaciones por correo gratis | 0.00 |
| SES | Alertas de stock bajo | 0.10 USD por 1,000 correos | < 0.01 |
| CloudTrail | 1 trail de eventos de administración | La primera copia es gratis; solo se paga el almacenamiento en S3 | incluido en S3 |
| IAM Access Analyzer | Analizador de acceso externo de la cuenta | Sin costo | 0.00 |
| Transferencia de datos | Salida a internet | 100 GB al mes gratis | 0.00 |
| GuardDuty | Fuentes básicas e inicios de sesión de RDS | **30 días de prueba gratis**; después, por volumen de eventos analizados | **1–3 (estimado)** |
| **Total** | | | **≈ 28–32** |

Notas:

- La parte fija (EC2, EBS, RDS, IPv4 y Secrets Manager) suma unos **27.22 USD**; el resto depende del uso y a este volumen son centavos.
- **GuardDuty** no tiene un precio fijo: cobra por los eventos de CloudTrail, los registros de flujo y DNS y los inicios de sesión de RDS que analiza. El rango de 1–3 USD es una estimación para una cuenta con este tráfico. El costo real se ve en la consola de GuardDuty (**Usage**), que proyecta el costo mensual durante la prueba; conviene revisarlo antes de que terminen los 30 días.
- **Retención de ECR.** La regla de ciclo de vida conserva las 10 entradas más recientes, con o sin tag. Una imagen subida como índice OCI con atestación ocupa tres entradas (índice, imagen y atestación); así suben hoy las imágenes construidas en GitHub Actions, como la versión actual `f29edec`. Una imagen con un solo manifiesto ocupa una, como la imagen rota del simulacro de rollback, que se conserva en ECR como evidencia. Al 9 de diciembre de 2026 el repositorio tiene 7 entradas (`be7532f`, `f29edec` y la imagen del simulacro). Con imágenes de tres entradas se conservan unas 3 versiones, y las entradas sin tag de una versión vieja podrían expirar antes que su índice. Para que cada versión ocupe una sola entrada, el build tendría que usar `docker build --provenance=false`.
- **Créditos de CPU de RDS.** Las instancias `t4g` de RDS siempre están en modo unlimited: si la CPU agota sus créditos, AWS cobra los excedentes. La alarma `inventrack-rds-creditos-cpu-cobrados` avisa en cuanto se cobra el primero ([`infra/monitoring.tf`](../infra/monitoring.tf)).
- Se evitaron a propósito los componentes caros: no hay NAT Gateway (unos 33 USD al mes, más el tráfico), ni ALB (unos 16 USD al mes, más LCU), ni monitoreo detallado de EC2, ni Multi-AZ, ni autoescalado de disco.

## Capa gratuita y créditos

Lo que cubre la capa gratuita depende de cuándo se creó la cuenta de AWS:

- **Cuentas con la capa gratuita clásica de 12 meses** (creadas antes del 15 de julio de 2025): incluye cada mes 750 horas de instancias micro de EC2 y de RDS Single-AZ, 20 GB de almacenamiento de RDS, 30 GB de EBS y 750 horas de IPv4 pública. Con eso, casi toda la parte fija puede quedar en 0.
- **Cuentas con el plan gratuito actual** (creadas desde el 15 de julio de 2025): el uso se descuenta de los créditos de AWS que da el plan, con fecha de vencimiento.
- Los niveles **siempre gratuitos** (Lambda, EventBridge Scheduler, SNS, las primeras 10 alarmas y métricas de CloudWatch, la primera copia de CloudTrail, 100 GB de salida de datos) aplican en ambos casos.

Hoy el costo de InvenTrack lo cubren créditos de AWS. Para saber qué parte cubre cada beneficio en esta cuenta, revisar **Billing → Free tier** y **Billing → Credits** en la consola.

## Presupuesto y alertas

El presupuesto `limite-mensual-5usd` (AWS Budgets, mensual, 5 USD) envía correos en tres casos:

| Tipo | Umbral | Equivale a |
|---|---|---|
| Gasto real | > 20 % | 1 USD |
| Gasto real | > 100 % | 5 USD |
| Pronóstico | > 100 % | se proyecta pasar de 5 USD en el mes |

El 9 de diciembre de 2026, el presupuesto registraba **0.00 USD** de gasto y las tres notificaciones estaban en OK. La facturación de AWS se actualiza con algunas horas de retraso, así que esa cifra no incluye el uso más reciente.

El presupuesto se creó fuera de Terraform. El límite de 5 USD es deliberadamente bajo: es una alarma temprana para detectar cualquier gasto que no cubran los créditos, no un tope (AWS Budgets avisa, pero no detiene los recursos).

## Alternativa mínima para un negocio pequeño

Para una ferretería o papelería real con pocos usuarios y sin un SLA formal, esta arquitectura es más de lo necesario. Lo mínimo razonable sería:

| Opción | Qué incluye | Costo de lista aproximado |
|---|---|---|
| **Lightsail**, plan de 512 MB con IPv4 | App y PostgreSQL en la misma instancia con Docker Compose, Caddy para HTTPS y `pg_dump` diario a S3 | ~5 USD/mes, pero 512 MB queda justo para Node y PostgreSQL juntos |
| **Lightsail**, plan de 1 GB con IPv4 (recomendado) | Lo mismo, con margen de memoria (igual que la `t3.micro` actual) | ~7 USD/mes |
| Snapshots automáticos de Lightsail | Copia diaria del disco | ~0.05 USD/GB-mes |

Qué se pierde frente a la arquitectura actual: la base administrada (parches, recuperación a un punto en el tiempo y TLS obligatorio de RDS), la base aislada en una red privada, la separación de roles de IAM entre el servidor, la app y GitHub, y parte de la observabilidad. Qué se conserva: HTTPS, el mismo `Dockerfile` y casi el mismo `compose.yml` y `Caddyfile`, respaldos diarios con su script de prueba de restauración y despliegue desde GitHub. Esta arquitectura es la que propondría para un cliente con un SLA o con datos que requieran auditoría.
