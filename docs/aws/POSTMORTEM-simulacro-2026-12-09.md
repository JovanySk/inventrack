# Postmortem: simulacros de operación del 9 de diciembre de 2026

Este documento sigue el formato de postmortem **sin culpables** (*blameless*): describe qué pasó, cómo se detectó y se resolvió y qué se puede mejorar en el sistema, no quién se equivocó. Las dos fallas fueron **simulacros planeados** en producción (https://inventrack.3.130.221.112.sslip.io) para comprobar que las alarmas, los avisos por correo, el [RUNBOOK](RUNBOOK.md) y el rollback automático funcionan de verdad, no solo en el código.

Las horas están en UTC y, entre paréntesis, en hora del centro de México (UTC-6). Todas salen de registros reales: historial de la alarma en CloudWatch, métricas de SNS, salida de `deploy.sh` en `/inventrack/despliegues` y un sondeo externo cada 5 segundos.

| Simulacro | Qué se forzó | Tiempo sin servicio | Resultado |
|---|---|---|---|
| [1. Sitio caído](#simulacro-1-sitio-caído) | Se detuvo el contenedor de la app | ~8 min 40 s | La alarma se disparó, llegó el correo, se recuperó con el RUNBOOK y llegó el correo de recuperación |
| [2. Rollback automático](#simulacro-2-despliegue-de-una-imagen-rota-y-rollback-automático) | Se desplegó una imagen que no arranca | ~25 s | `deploy.sh` detectó la falla y regresó solo a la versión anterior |

---

## Simulacro 1: sitio caído

### Resumen

A las 11:29:28 UTC se detuvo a propósito el contenedor de la app (`docker stop` por SSM Run Command). La Lambda de disponibilidad registró la caída, la alarma `inventrack-sitio-caido` pasó a ALARM a las 11:36:40 y SNS entregó el aviso por correo. A las 11:37:04 el operador inició la recuperación siguiendo el RUNBOOK (redespliegue de la versión actual con el documento SSM `inventrack-desplegar`), y a las 11:38:07 el sitio respondía de nuevo. La alarma regresó a OK a las 11:41:40 y llegó el correo de recuperación.

### Impacto

- **Sitio sin servicio durante ~8 min 40 s** (11:29:28 a 11:38:07 UTC) para cualquier visitante: Caddy seguía arriba, pero la app no respondía.
- Sin pérdida de datos: la base de datos (RDS) no se tocó.
- Al ser una demo, no hubo usuarios reales afectados.

### Línea de tiempo

| UTC | México (UTC-6) | Evento |
|---|---|---|
| 11:29:28 | 05:29:28 | Inicio: se detiene el contenedor de la app (`docker stop` por SSM). |
| 11:30 y 11:35 | 05:30 y 05:35 | La Lambda `inventrack-uptime` mide `Disponible = 0` en los periodos de 5 min de las 11:30 y las 11:35. |
| 11:36:40 | 05:36:40 | **Detección**: la alarma `inventrack-sitio-caido` pasa de OK a ALARM (2 periodos de 5 min con `Disponible` < 1). |
| 11:35–11:40 | 05:35–05:40 | SNS entrega la notificación por correo (`NumberOfNotificationsDelivered` = 1, `NumberOfNotificationsFailed` = 0). |
| 11:37:04 | 05:37:04 | **Respuesta**: el operador inicia la recuperación según el [RUNBOOK](RUNBOOK.md#sitio-caido): redespliegue de la versión en producción (`f29edec`) con `inventrack-desplegar`. |
| 11:38:07 | 05:38:07 | **Servicio restablecido**: el despliegue termina en `Success` y `/api/health` responde `ok`. |
| 11:41:40 | 05:41:40 | La alarma regresa a OK con la siguiente medición de la Lambda. |
| 11:40–11:45 | 05:40–05:45 | SNS entrega el correo de recuperación (`NumberOfNotificationsDelivered` = 1, sin fallas). |

| Medida | Valor |
|---|---|
| Tiempo total sin servicio | ~8 min 40 s (11:29:28 a 11:38:07) |
| Tiempo de detección (de la caída a la alarma) | ~7 min 12 s (11:29:28 a 11:36:40) |
| Tiempo de recuperación tras la alerta | ~1.5 min (11:36:40 a 11:38:07); la respuesta empezó 24 s después de la alarma |

<p align="center">
  <img src="../screenshots/aws/06-simulacro-alarma.png" alt="Métrica Disponible y umbral de la alarma inventrack-sitio-caido durante el simulacro" width="900"><br>
  <sub>Métrica <code>Disponible</code> (mínimo por 5 min) contra el umbral de la alarma, en hora UTC. La franja roja es el periodo sin servicio; las líneas marcan la alarma, el redespliegue y el regreso a OK.</sub>
</p>

### Detección

La detección funcionó como está diseñada: la Lambda mide `/api/health` desde fuera cada 5 minutos y la alarma exige 2 periodos seguidos de 5 minutos con `Disponible` < 1. Con ese diseño, el tiempo de detección depende de en qué punto del ciclo cae la falla; aquí fue de ~7 min 12 s. Los dos correos (ALARM y OK) se entregaron sin fallas, según las métricas del tema SNS.

### Respuesta

Se siguió el procedimiento [sitio-caido](RUNBOOK.md#sitio-caido) del RUNBOOK. La acción de recuperación fue redesplegar la versión actual (`f29edec`) con el mismo documento SSM que usa el pipeline ([Despliegue manual y rollback](RUNBOOK.md#despliegue-manual-y-rollback)). El redespliegue tardó ~1 minuto (11:37:04 a 11:38:07).

### Causa (simulada)

El contenedor de la app se detuvo a mano con `docker stop`. Es la causa simulada a propósito; no hubo una falla real en la app ni en la infraestructura. La política `restart: unless-stopped` de Docker Compose **no** reinicia un contenedor detenido manualmente, por diseño, así que el sitio se quedó abajo hasta la intervención del operador.

### Qué funcionó

- La medición externa registró la caída y la alarma se disparó sin intervención.
- SNS entregó el aviso y el correo de recuperación (0 notificaciones fallidas).
- El RUNBOOK tenía el procedimiento exacto y el redespliegue por `inventrack-desplegar` restableció el servicio en ~1 minuto, sin SSH.
- La base de datos y los datos no se vieron afectados.

### Qué se puede mejorar

- **Tiempo de detección de ~7 minutos.** Viene de la frecuencia de 5 minutos de la Lambda y de exigir 2 periodos. Medir cada minuto y alarmar con, por ejemplo, 3 de 5 datapoints bajaría la detección a unos 3 minutos sin muchas falsas alarmas; el costo sigue dentro del nivel gratuito de Lambda y Scheduler, pero hay que revisarlo.
- **El reinicio automático no cubre un `docker stop` manual.** `restart: unless-stopped` solo actúa si el contenedor termina por sí mismo. Un proceso que detecte un contenedor detenido y lo vuelva a levantar (o un chequeo en el host que alimente una acción de SSM) reduciría la dependencia del operador.
- **Un solo canal de aviso.** Hoy las alarmas solo llegan por correo. Un segundo canal (SMS, Slack o una app de guardia) evitaría que un aviso pase desapercibido.
- **Recuperación automática del sitio caído.** La alarma solo avisa; podría también ejecutar el redespliegue de la versión actual (por ejemplo, con una acción de SSM o una Lambda), con un límite de intentos.

### Acciones

| Acción | Responsable | Estado |
|---|---|---|
| Documentar el simulacro y sus tiempos (este documento) | operador | Hecho |
| Evaluar medir cada minuto y alarmar con 3 de 5 datapoints | operador | Pendiente |
| Evaluar un segundo canal de alertas (SMS o mensajería) | operador | Pendiente |
| Evaluar la recuperación automática (reinicio del contenedor o redespliegue desde la alarma) | operador | Pendiente |
| Repetir el simulacro después de cada cambio en el monitoreo | operador | Pendiente |

---

## Simulacro 2: despliegue de una imagen rota y rollback automático

### Resumen

Se desplegó a propósito una imagen que no arranca para comprobar el rollback automático de [`deploy/deploy.sh`](../../deploy/deploy.sh). La imagen (tag `f5838d6ee71b289b4fbe0cd86e68d0fa5c3cd18f`) se construyó a partir de la versión buena con un `CMD` que termina con `exit 1`, y se desplegó con el mismo documento SSM `inventrack-desplegar` que usa el pipeline. `deploy.sh` detectó que la versión nueva no pasó el chequeo de salud y regresó sola a la versión anterior (`f29edec`), con su imagen y su configuración.

### Impacto

- **~25 s sin servicio**: el sondeo externo cada 5 segundos registró 5 sondeos sin respuesta y después respuestas 200.
- Sin pérdida de datos. La Lambda de disponibilidad, que mide cada 5 minutos, no registró la interrupción (el periodo de las 11:25 UTC quedó en `Disponible = 1`), así que la alarma no se disparó.

### Línea de tiempo

Log real de `deploy.sh` (grupo `/inventrack/despliegues`):

| UTC | México (UTC-6) | Evento |
|---|---|---|
| 11:23:49 | 05:23:49 | `Desplegando f5838d6... (anterior: f29edec...)` |
| 11:24:02 | 05:24:02 | `ERROR: no paso el chequeo de salud` |
| 11:24:02 | 05:24:02 | `Rollback a f29edec (imagen y configuracion anteriores)` |
| 11:24:34 | 05:24:34 | `Rollback completado` |

### Detección y respuesta

No hubo intervención humana. El chequeo de salud de `deploy.sh` detectó la falla 13 s después de iniciar el despliegue y el rollback terminó 32 s después.

### Causa (simulada)

La imagen tenía un `CMD` que termina con `exit 1`: el contenedor nunca queda `healthy`. Representa una versión que pasa el build pero no arranca en producción (por ejemplo, una variable de entorno faltante).

### Qué funcionó

- El rollback automático regresó a la imagen **y** a la configuración anteriores sin intervención.
- El parámetro `/inventrack/image_tag` quedó en `f29edec`: la versión rota nunca se registró como la versión en producción.
- La salida completa quedó en CloudWatch para revisarla después.
- La imagen rota sigue en ECR como evidencia; la regla de ciclo de vida conserva las 10 entradas más recientes, así que expirará sola.

### Qué se puede mejorar

- **Interrupciones cortas invisibles al monitoreo.** Con una medición cada 5 minutos, una caída de ~25 s no deja rastro en `Disponible`. Medir cada minuto (ver el simulacro 1) ayudaría, aunque una caída de segundos puede seguir sin verse.
- **Despliegue sin interrupción.** Con una sola instancia, el cambio de contenedor deja unos segundos sin servicio. Levantar la versión nueva junto a la anterior y cambiar el tráfico en Caddy solo cuando esté saludable (*blue/green*) evitaría esa ventana.

### Acciones

| Acción | Responsable | Estado |
|---|---|---|
| Documentar el simulacro (este documento) | operador | Hecho |
| Conservar la imagen rota en ECR como evidencia hasta que expire por la regla de ciclo de vida | operador | Hecho |
| Evaluar un despliegue *blue/green* en el mismo host con Caddy | operador | Pendiente |

---

## Contexto: la alarma en ALARM durante la puesta en marcha

En el historial de `inventrack-sitio-caido` aparece otro periodo en ALARM: de 09:50 a 10:36 UTC (03:50 a 04:36, hora de México) del mismo 9 de diciembre. **No fue una falla en producción.** Terraform creó la Lambda de disponibilidad y la alarma antes de que existiera la primera versión desplegada: la Lambda empezó a medir y recibía `Connection refused`, porque todavía no había app que respondiera. La alarma pasó de INSUFFICIENT_DATA a ALARM a las 09:50:40 y regresó a OK a las 10:36:40, después del primer despliegue (10:31 UTC, 04:31 en México). Es el comportamiento esperado de una alarma que cuenta los datos faltantes y las fallas como caída. Para una próxima puesta en marcha, conviene crear la alarma con las acciones desactivadas y activarlas después del primer despliegue.
