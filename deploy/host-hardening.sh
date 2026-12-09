#!/bin/bash
# Endurecimiento del servidor (Amazon Linux 2023). Idempotente: se puede correr las veces que haga falta.
# Se ejecuta como root desde el arranque (bootstrap) y a mano por SSM:
#   sudo /opt/inventrack/host-hardening.sh
# Hace tres cosas:
#   a) dnf apunta a la version "latest" del repositorio, para que dnf-automatic reciba parches reales.
#   b) Bloquea el servicio de metadatos (IMDS) para todos los contenedores, con una regla en la cadena
#      DOCKER-USER que aplica un servicio systemd (persiste tras reinicios). Es una segunda barrera:
#      la primera es http_put_response_hop_limit = 1 en la instancia (infra/compute.tf), que ya impide
#      a los contenedores obtener el token de IMDSv2 desde el arranque, antes de que corra este servicio.
#      La app recibe credenciales propias, solo de SES, con app-credenciales.sh.
#   c) Instala o verifica el plugin docker compose con su SHA-256 publicado; aborta si no coincide.
#
# Orden en un servidor que ya existe (configurado antes de este cambio):
#   1) terraform apply   (sube los archivos nuevos de deploy/, crea el rol app_correo y pone hop limit 1)
#   2) un despliegue      (deploy.sh crea las credenciales de la app y recrea los contenedores)
#   3) este script        (si corre antes del paso 2, la app vieja pierde el acceso a SES hasta el despliegue)
set -euo pipefail

log() { echo "$(date -u +%FT%TZ) [host-hardening] $*"; }

if [ "$(id -u)" -ne 0 ]; then
  echo "Este script debe correr como root" >&2
  exit 1
fi

# --- a) Parches reales con dnf-automatic -------------------------------------------------------
# En AL2023 el repositorio queda fijo en la version con la que se creo la AMI; con "latest"
# dnf (y dnf-automatic) ven las actualizaciones de seguridad publicadas despues.
mkdir -p /etc/dnf/vars
if [ "$(cat /etc/dnf/vars/releasever 2>/dev/null || true)" != "latest" ]; then
  echo latest > /etc/dnf/vars/releasever
  log "releasever = latest"
fi
if [ -f /etc/dnf/automatic.conf ]; then
  sed -i 's/^upgrade_type.*/upgrade_type = security/; s/^apply_updates.*/apply_updates = yes/' /etc/dnf/automatic.conf
  systemctl enable --now dnf-automatic.timer >/dev/null 2>&1 || log "AVISO: no se pudo activar dnf-automatic.timer"
fi

# --- c) Plugin docker compose verificado ------------------------------------------------------
# Se hace antes que b) porque no depende de la red de Docker.
COMPOSE_VERSION=v2.29.7
case "$(uname -m)" in
  x86_64)  COMPOSE_ARCH=x86_64;  COMPOSE_SHA_FIJO=383ce6698cd5d5bbf958d2c8489ed75094e34a77d340404d9f32c4ae9e12baf0 ;;
  aarch64) COMPOSE_ARCH=aarch64; COMPOSE_SHA_FIJO=6e9fbd5daa20dca5d7d89145081ae8155d68ef2928b497d9f85b54fe0f9dbb2c ;;
  *) echo "Arquitectura no soportada: $(uname -m)" >&2; exit 1 ;;
esac
COMPOSE_URL="https://github.com/docker/compose/releases/download/$COMPOSE_VERSION/docker-compose-linux-$COMPOSE_ARCH"
COMPOSE_DESTINO=/usr/libexec/docker/cli-plugins/docker-compose

# El hash esperado se toma del .sha256 publicado en el release y ademas debe coincidir con el
# que esta fijo en este script (revisado en git): si el release cambiara, se aborta.
SHA_PUBLICADO=$(curl -fsSL --retry 3 "$COMPOSE_URL.sha256" | awk '{print $1}')
if [ "$SHA_PUBLICADO" != "$COMPOSE_SHA_FIJO" ]; then
  echo "ERROR: el SHA-256 publicado de docker compose ($SHA_PUBLICADO) no coincide con el esperado" >&2
  exit 1
fi

if [ -f "$COMPOSE_DESTINO" ] && [ "$(sha256sum "$COMPOSE_DESTINO" | awk '{print $1}')" = "$COMPOSE_SHA_FIJO" ]; then
  log "docker compose $COMPOSE_VERSION ya instalado y verificado"
else
  TMP_COMPOSE=$(mktemp)
  trap 'rm -f "$TMP_COMPOSE"' EXIT
  curl -fsSL --retry 3 "$COMPOSE_URL" -o "$TMP_COMPOSE"
  SHA_DESCARGA=$(sha256sum "$TMP_COMPOSE" | awk '{print $1}')
  if [ "$SHA_DESCARGA" != "$COMPOSE_SHA_FIJO" ]; then
    echo "ERROR: el SHA-256 del plugin descargado ($SHA_DESCARGA) no coincide; no se instala" >&2
    exit 1
  fi
  mkdir -p "$(dirname "$COMPOSE_DESTINO")"
  install -m 0755 -o root -g root "$TMP_COMPOSE" "$COMPOSE_DESTINO"
  log "docker compose $COMPOSE_VERSION instalado (SHA-256 verificado)"
fi

# --- b) IMDS cerrado para los contenedores -----------------------------------------------------
# iptables en AL2023 lo da el paquete iptables-nft (Docker lo usa para sus propias reglas).
if ! command -v iptables >/dev/null 2>&1; then
  log "Instalando iptables-nft"
  dnf -y install iptables-nft
fi

cat > /usr/local/sbin/inventrack-imds-guard <<'GUARD'
#!/bin/bash
# Regla en DOCKER-USER: ningun contenedor llega a IMDS (169.254.169.254).
# El trafico del propio host no pasa por FORWARD, asi que el host (SSM, CloudWatch, scripts) no se afecta.
# Uso: inventrack-imds-guard aplicar|quitar   (lo llama inventrack-imds-guard.service)
set -euo pipefail
IMDS=169.254.169.254/32
# IP de la app en versiones anteriores, que tenia una excepcion; solo se usa para borrar esa regla vieja
APP_IP_ANTERIOR=172.30.0.10/32
MARCA=inventrack-imds

quitar() {
  while iptables -w -D DOCKER-USER -s "$APP_IP_ANTERIOR" -d "$IMDS" -m comment --comment "$MARCA" -j RETURN 2>/dev/null; do :; done
  while iptables -w -D DOCKER-USER -d "$IMDS" -m comment --comment "$MARCA" -j REJECT 2>/dev/null; do :; done
}

case "${1:-}" in
  aplicar)
    # Docker crea la cadena DOCKER-USER al arrancar; se espera hasta 60 s
    for _ in $(seq 1 60); do
      iptables -w -n -L DOCKER-USER >/dev/null 2>&1 && break
      sleep 1
    done
    if ! iptables -w -n -L DOCKER-USER >/dev/null 2>&1; then
      echo "No existe la cadena DOCKER-USER (Docker no esta corriendo)" >&2
      exit 1
    fi
    # Borrar y volver a insertar: nunca quedan reglas duplicadas
    quitar
    iptables -w -I DOCKER-USER 1 -d "$IMDS" -m comment --comment "$MARCA" -j REJECT
    ;;
  quitar)
    quitar
    ;;
  *)
    echo "Uso: $0 aplicar|quitar" >&2
    exit 2
    ;;
esac
GUARD
chmod 0755 /usr/local/sbin/inventrack-imds-guard

# PartOf/Requires: si Docker se reinicia, este servicio se reinicia despues y vuelve a poner las reglas.
# WantedBy=docker.service: si Docker se detiene y se vuelve a iniciar, este servicio tambien arranca.
cat > /etc/systemd/system/inventrack-imds-guard.service <<'UNIT'
[Unit]
Description=Bloquea IMDS para todos los contenedores (InvenTrack)
After=docker.service
Requires=docker.service
PartOf=docker.service

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/local/sbin/inventrack-imds-guard aplicar
ExecStop=/usr/local/sbin/inventrack-imds-guard quitar

[Install]
WantedBy=multi-user.target docker.service
UNIT

systemctl daemon-reload
systemctl enable inventrack-imds-guard.service >/dev/null 2>&1
# restart (no solo start): con RemainAfterExit un start no volveria a aplicar las reglas
systemctl restart inventrack-imds-guard.service
log "Reglas de IMDS aplicadas:"
iptables -w -n -L DOCKER-USER --line-numbers | grep -E "inventrack-imds|^Chain" || true

log "Endurecimiento terminado"
