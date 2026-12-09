# Runbook de operación: InvenTrack en AWS

Procedimientos para atender cada alarma. Regla general: **primero restablecer el servicio, después buscar la causa de fondo y documentarla**.

Conectarse al servidor (sin SSH):

```bash
aws ssm start-session --target <instance-id> --region us-east-2
sudo -i && cd /opt/inventrack
```

Comandos que se usan en casi todos los casos:

```bash
docker compose --env-file .compose.env ps                 # estado de los contenedores
docker compose --env-file .compose.env logs --tail 100 app
curl -s localhost:3000/api/health 2>/dev/null || docker exec inventrack-app-1 node -e "fetch('http://127.0.0.1:3000/api/health').then(r=>r.text()).then(console.log)"
df -h /  ;  free -h  ;  uptime
```

En CloudWatch Logs Insights, grupo `/inventrack/app`, para ver los últimos errores:

```
fields @timestamp, msg, path, requestId | filter level = 'ERROR' | sort @timestamp desc | limit 50
```

---

## sitio-caido

1. Confirmar desde fuera: `curl -I https://<dominio>/api/health`.
2. ¿La instancia está corriendo y pasa los status checks? (consola EC2 o `aws ec2 describe-instance-status`).
3. Entrar por SSM y revisar `docker compose ps`. Si `app` no está `healthy`, ver sus logs.
4. Si `db` sale `error` en `/api/health`: ir a [base-de-datos](#base-de-datos).
5. ¿Hubo un deploy reciente? Volver a la versión anterior: `./deploy.sh <etiqueta-anterior>` (las etiquetas están en ECR; la actual en el parámetro `/inventrack/image_tag`).
6. Restablecido el servicio: documentar en un postmortem (qué pasó, impacto, causa, acciones).

## errores-app

1. Logs Insights con la consulta de arriba: agrupar por `path` y `msg`.
2. Cada respuesta 500 lleva `requestId`: buscarlo para ver el error completo.
3. Si empezó con un deploy, hacer rollback y abrir un issue con la evidencia.

## cpu-alta

1. `top` en el servidor: ¿es el proceso `node`?
2. Revisar si hay mucho tráfico (logs de Caddy, grupo `/inventrack/caddy`) o un ciclo en la app.
3. Mitigar: `docker compose restart app`. Si la carga es legítima y constante, proponer instancia más grande (cambio planeado).

## memoria-alta

1. `free -h` y `docker stats --no-stream`.
2. La app tiene límite de 512 MB; si se reinicia sola por memoria, aparece en `docker inspect inventrack-app-1 --format '{{.RestartCount}}'`.
3. Mitigar con `docker compose restart app` y buscar la fuga en los logs.

## disco-lleno

1. `df -h /` y `du -xh / --max-depth=2 2>/dev/null | sort -h | tail`.
2. Casi siempre son imágenes viejas: `docker image prune -af`.
3. Los logs no se guardan en el disco (van a CloudWatch), así que no deberían crecer.

## instancia-caida

Las alarmas de status check **recuperan o reinician la instancia solas**. Al recibir el correo:
1. Esperar 5–10 minutos y verificar `/api/health`.
2. Docker y los contenedores arrancan solos (`restart: unless-stopped`).
3. Si no regresa, revisar la consola EC2 → Monitoreo → captura de pantalla de la instancia.

## base-de-datos

1. Consola RDS → la instancia → Monitoreo (CPU, conexiones, espacio).
2. Consultas lentas: grupo de logs `/aws/rds/instance/inventrack-db/postgresql` (se registran las de más de 1 s).
3. Espacio bajo: revisar tablas grandes; aumentar el almacenamiento es un cambio planeado (`db_allocated_storage` en Terraform).

## respaldo

1. Ver el último intento: `journalctl -u inventrack-backup --since "2 days ago"`.
2. Ejecutar a mano: `./backup.sh`.
3. Probar la restauración del último respaldo: `./restore.sh` (crea una base temporal, cuenta filas y la borra).

## Despliegue manual y rollback

```bash
./deploy.sh <etiqueta>     # despliega; si no queda saludable en 2 min regresa sola a la anterior
```

## Cambios de infraestructura

Todos los cambios van por Terraform (`infra/`), con `terraform plan` revisado antes de `apply`. Nada se cambia a mano en la consola.
