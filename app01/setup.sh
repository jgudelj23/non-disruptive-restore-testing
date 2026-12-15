#!/usr/bin/env bash
# app01: aplikacija za narudžbe (FastAPI iza nginxa s certifikatom iz LAB CA).
source "$(dirname "$0")/../common/common.sh"
[ -f "$LAB_ROOT/export/app01.key" ] || die "nema export/app01.key – prvo pokreni dc01 i dohvat certifikata"

base
set_fqdn app01 "$APP_IP"
set_dns "$DC_IP"
set_ntp
log "paketi"
apt_install python3-venv nginx fonts-dejavu-core
trust_lab_ca

id narudzbe &>/dev/null || useradd --system --home /opt/narudzbe --shell /usr/sbin/nologin narudzbe
install -d /opt/narudzbe /etc/narudzbe
cp "$LAB_ROOT"/app/*.py "$LAB_ROOT"/app/requirements.txt /opt/narudzbe/
log "Python okruženje"
[ -d /opt/narudzbe/venv ] || python3 -m venv /opt/narudzbe/venv
/opt/narudzbe/venv/bin/pip install -q --upgrade pip
/opt/narudzbe/venv/bin/pip install -q -r /opt/narudzbe/requirements.txt

cat > /etc/narudzbe/app.env <<EOF
LDAP_URL=ldaps://dc01.$DOMAIN
LDAP_CA_FILE=/usr/local/share/ca-certificates/lab-ca.crt
LDAP_BASE_DN=$BASE_DN
LDAP_BIND_USER=svc-app@$DOMAIN
LDAP_BIND_PASSWORD=$SVC_APP_PASS
DB_DSN=postgresql://app:$DB_APP_PASS@db01.$DOMAIN/narudzbe
SMB_SERVER=fs01.$DOMAIN
SMB_SHARE=racuni
SMB_USER=svc-app@$DOMAIN
SMB_PASSWORD=$SVC_APP_PASS
SMTP_HOST=$GW_IP
SMTP_PORT=1025
MAIL_TO=prodaja@$DOMAIN
PARTNER_API=http://$GW_IP:8080
SESSION_SECRET=$SESSION_SECRET
EOF
chown root:narudzbe /etc/narudzbe/app.env
chmod 640 /etc/narudzbe/app.env

log "certifikat i nginx"
install -m 644 "$LAB_ROOT/export/app01.crt" /etc/ssl/certs/app01.crt
install -m 600 "$LAB_ROOT/export/app01.key" /etc/ssl/private/app01.key
install -m 644 "$LAB_ROOT/app/deploy/nginx-narudzbe.conf" /etc/nginx/sites-available/narudzbe
ln -sf /etc/nginx/sites-available/narudzbe /etc/nginx/sites-enabled/narudzbe
rm -f /etc/nginx/sites-enabled/default
nginx -t

install -m 644 "$LAB_ROOT"/app/deploy/narudzbe.service "$LAB_ROOT"/app/deploy/orders-sync.service \
  "$LAB_ROOT"/app/deploy/orders-sync.timer /etc/systemd/system/
systemctl daemon-reload
systemctl enable --now narudzbe orders-sync.timer
systemctl restart narudzbe nginx

log "čekam /health"
if wait_for "zdravlje aplikacije" 60 curl -fsS --cacert /usr/local/share/ca-certificates/lab-ca.crt \
     "https://app01.$DOMAIN/health"; then
  log "app01 gotov: https://app01.$DOMAIN"
fi
