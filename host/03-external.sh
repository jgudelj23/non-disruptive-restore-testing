#!/usr/bin/env bash
# "Vanjski" servisi na hostu (10.10.10.1): Mailpit kao pravi SMTP, partnerski API, NTP
# za produkciju i cron koji stvara narudžbe (da RPO ima što izmjeriti).
source "$(dirname "$0")/lib.sh"

log "NTP za produkciju"
mkdir -p /etc/chrony/conf.d
echo "allow 10.10.10.0/24" > /etc/chrony/conf.d/lab.conf
systemctl restart chrony

log "Mailpit (produkcijski SMTP)"
command -v mailpit >/dev/null || curl -sL https://raw.githubusercontent.com/axllent/mailpit/develop/install.sh | bash
cat > /etc/systemd/system/lab-mailpit.service <<EOF
[Unit]
Description=Mailpit – "vanjski" SMTP za produkciju laboratorija
After=network-online.target
[Service]
ExecStart=/usr/local/bin/mailpit --smtp $GW_IP:1025 --listen 0.0.0.0:8025
Restart=always
[Install]
WantedBy=multi-user.target
EOF

log "partnerski API"
cat > /etc/systemd/system/lab-partner-api.service <<EOF
[Unit]
Description=Partnerski API – "vanjski" servis za produkciju laboratorija
After=network-online.target
[Service]
ExecStart=/usr/bin/python3 $LAB_ROOT/common/fake_partner.py --name partner --bind $GW_IP --port 8080 --log /var/log/partner-api.log
Restart=always
[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload
systemctl enable --now lab-mailpit lab-partner-api

log "promet: nova narudžba svakih 5 minuta"
cat > /etc/cron.d/lab-traffic <<EOF
*/5 * * * * root /usr/bin/python3 $LAB_ROOT/host/traffic.py >> /var/log/lab-traffic.log 2>&1
EOF
log "gotovo – Mailpit: http://<IP-hosta>:8025 · sljedeće: bash host/04-deploy.sh"
