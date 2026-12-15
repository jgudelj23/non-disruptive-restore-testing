#!/usr/bin/env bash
# test-gw: zamjenski servisi i testovi za bubble. Instalira se dok je na vmbr0
# (privremena adresa 10.10.10.250), a zatim ga host/06 seli na vmbr1 kao 10.10.10.1.
source "$(dirname "$0")/../common/common.sh"

base
set_fqdn test-gw "$GW_IP"
set_dns "$DC_IP"
log "paketi"
apt_install chrony python3-venv
trust_lab_ca

log "NTP poslužitelj za bubble"
mkdir -p /etc/chrony/conf.d
printf 'allow 10.10.10.0/24\nlocal stratum 8\n' > /etc/chrony/conf.d/lab.conf
systemctl restart chrony

log "Mailpit"
command -v mailpit >/dev/null || curl -sL https://raw.githubusercontent.com/axllent/mailpit/develop/install.sh | bash
cat > /etc/systemd/system/mailpit.service <<'EOF'
[Unit]
Description=Mailpit (zamjenski SMTP u bubbleu)
After=network.target
[Service]
ExecStart=/usr/local/bin/mailpit --smtp 0.0.0.0:1025 --listen 0.0.0.0:8025
Restart=always
[Install]
WantedBy=multi-user.target
EOF

log "mock-api i testovi"
install -d /opt/rt
install -m 755 "$LAB_ROOT/common/fake_partner.py" "$LAB_ROOT/testgw/tests.py" /opt/rt/
install -m 600 "$LAB_ROOT/lab.env" /opt/rt/lab.env
cat > /etc/systemd/system/mock-api.service <<'EOF'
[Unit]
Description=mock-api (zamjena za partnerski API u bubbleu)
After=network.target
[Service]
ExecStart=/usr/bin/python3 /opt/rt/fake_partner.py --name mock-api --port 8080 --log /var/log/mock-api.log
Restart=always
[Install]
WantedBy=multi-user.target
EOF
[ -d /opt/rt/venv ] || python3 -m venv /opt/rt/venv
/opt/rt/venv/bin/pip install -q --upgrade pip
/opt/rt/venv/bin/pip install -q requests "psycopg[binary]" smbprotocol

systemctl daemon-reload
systemctl enable --now mailpit mock-api
log "test-gw gotov – sada ga na hostu preseli u bubble: bash host/06-testgw-to-bubble.sh"
