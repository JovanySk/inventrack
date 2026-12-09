#!/bin/bash
# Credenciales temporales de AWS para la app, solo para enviar correo por SES.
# El contenedor de la app no puede llegar a IMDS (hop limit 1 y guardia de iptables), asi que no
# ve el rol de la instancia. Este script, que corre en el host, asume el rol /inventrack/config/app_correo_role
# (permiso unico: ses:SendEmail/SendRawEmail desde el remitente configurado) y deja las credenciales en
# $DIR_CRED/ses.json. compose.yml monta esa carpeta en /aws y el SDK de la app las lee con
# credential_process (AWS_CONFIG_FILE=/aws/config); cuando vencen, el SDK vuelve a leer el archivo.
# Uso: app-credenciales.sh            renueva las credenciales (lo llama deploy.sh y un timer cada 15 min)
#      app-credenciales.sh --instalar ademas instala/activa el timer de systemd (idempotente)
# Nunca imprime las credenciales.
source /opt/inventrack/lib.sh

DIR_CRED="$STATE_DIR/app-aws"
UID_APP=1000 # usuario "node" de la imagen node:alpine (USER node en el Dockerfile)

if [ "${1:-}" = "--instalar" ]; then
  cat > /etc/systemd/system/inventrack-app-credenciales.service <<'UNIT'
[Unit]
Description=Renueva las credenciales temporales (solo SES) de la app de InvenTrack
After=network-online.target
Wants=network-online.target
[Service]
Type=oneshot
ExecStart=/opt/inventrack/app-credenciales.sh
UNIT
  cat > /etc/systemd/system/inventrack-app-credenciales.timer <<'UNIT'
[Unit]
Description=Credenciales de la app cada 15 minutos (duran 1 hora)
[Timer]
OnBootSec=1min
OnUnitActiveSec=15min
Persistent=true
[Install]
WantedBy=timers.target
UNIT
  systemctl daemon-reload
  systemctl enable --now inventrack-app-credenciales.timer >/dev/null 2>&1
fi

ROL=$(param config/app_correo_role)
if [ -z "$ROL" ] || [ "$ROL" = "None" ]; then
  log "ERROR: falta el parametro config/app_correo_role (correr terraform apply)"
  exit 1
fi

install -d -m 0750 -o root -g "$UID_APP" "$DIR_CRED"
TMP=$(mktemp "$DIR_CRED/.ses.json.XXXXXX")
trap 'rm -f "$TMP"' EXIT
# Formato de credential_process (Version 1). La salida de aws va directo a jq, nunca a la consola.
aws sts assume-role --role-arn "$ROL" --role-session-name inventrack-app --duration-seconds 3600 --output json \
  | jq -e '{Version: 1, AccessKeyId: .Credentials.AccessKeyId, SecretAccessKey: .Credentials.SecretAccessKey,
            SessionToken: .Credentials.SessionToken, Expiration: .Credentials.Expiration}' > "$TMP"
chown "root:$UID_APP" "$TMP"
chmod 0640 "$TMP"
mv -f "$TMP" "$DIR_CRED/ses.json"
trap - EXIT

if [ ! -f "$DIR_CRED/config" ]; then
  printf '[default]\ncredential_process = cat /aws/ses.json\n' > "$DIR_CRED/config"
  chown "root:$UID_APP" "$DIR_CRED/config"
  chmod 0640 "$DIR_CRED/config"
fi
log "Credenciales de la app renovadas (solo SES, duran 1 hora)"
