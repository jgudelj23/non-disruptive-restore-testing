#!/usr/bin/env bash
# dc01: Samba AD DC + DNS + interna CA (laboratorijski korijenski CA).
source "$(dirname "$0")/../common/common.sh"

base
set_fqdn dc01 "$DC_IP"
log "Samba AD paketi"
apt_install samba winbind krb5-user smbclient ldb-tools openssl chrony

if [ ! -f /var/lib/samba/private/sam.ldb ]; then
  log "provizija domene $REALM"
  systemctl disable --now smbd nmbd winbind 2>/dev/null || true
  systemctl mask smbd nmbd winbind
  rm -f /etc/samba/smb.conf
  samba-tool domain provision --realm="$REALM" --domain="$WORKGROUP" --server-role=dc \
    --dns-backend=SAMBA_INTERNAL --adminpass="$ADMIN_PASS" --host-ip="$DC_IP" \
    --option="dns forwarder = 1.1.1.1"
  cp /var/lib/samba/private/krb5.conf /etc/krb5.conf
fi

set_dns 127.0.0.1
mkdir -p /etc/chrony/sources.d
echo "server $GW_IP iburst prefer" > /etc/chrony/sources.d/lab.sources
systemctl restart chrony || true

# ---------------------------------------------------------------- interna CA
log "interna CA u /root/ca"
CA=/root/ca
mkdir -p "$CA" && cd "$CA"
if [ ! -f ca.key ]; then
  cat > ca.cnf <<'EOF'
[req]
distinguished_name = dn
x509_extensions = v3_ca
prompt = no
[dn]
CN = LAB Root CA
O = lab.internal
[v3_ca]
basicConstraints = critical,CA:TRUE
keyUsage = critical,keyCertSign,cRLSign
subjectKeyIdentifier = hash
authorityKeyIdentifier = keyid:always
EOF
  openssl req -x509 -newkey rsa:3072 -nodes -keyout ca.key -out ca.crt -days 825 -config ca.cnf
  chmod 600 ca.key
fi

issue() {  # issue <kratko-ime>: ključ + certifikat potpisan LAB CA-om
  local n=$1
  cat > "$n.ext" <<EOF
basicConstraints = CA:FALSE
keyUsage = critical,digitalSignature,keyEncipherment
extendedKeyUsage = serverAuth
subjectAltName = DNS:$n.$DOMAIN,DNS:$n
subjectKeyIdentifier = hash
authorityKeyIdentifier = keyid,issuer
EOF
  openssl req -newkey rsa:2048 -nodes -keyout "$n.key" -out "$n.csr" -subj "/CN=$n.$DOMAIN"
  openssl x509 -req -in "$n.csr" -CA ca.crt -CAkey ca.key -CAcreateserial \
    -out "$n.crt" -days 365 -extfile "$n.ext"
  chmod 600 "$n.key"
}
[ -f dc01.crt ] || issue dc01
[ -f app01.crt ] || issue app01

# LDAPS s certifikatom iz LAB CA
TLS=/var/lib/samba/private/tls
install -d -m 700 "$TLS"
install -m 600 dc01.key "$TLS/lab-dc01.key"
install -m 644 dc01.crt "$TLS/lab-dc01.crt"
install -m 644 ca.crt "$TLS/lab-ca.crt"
if ! grep -q "lab-dc01.crt" /etc/samba/smb.conf; then
  printf '\ttls enabled = yes\n\ttls keyfile = %s\n\ttls certfile = %s\n\ttls cafile = %s\n' \
    "$TLS/lab-dc01.key" "$TLS/lab-dc01.crt" "$TLS/lab-ca.crt" > /tmp/lab-tls.conf
  sed -i '/^\[global\]/r /tmp/lab-tls.conf' /etc/samba/smb.conf
fi

log "pokrećem samba-ad-dc"
systemctl unmask samba-ad-dc
systemctl enable samba-ad-dc
systemctl restart samba-ad-dc
wait_for "DNS na dc01" 60 host -t A "dc01.$DOMAIN" 127.0.0.1

# ---------------------------------------------------------------- DNS i korisnici
log "DNS zapisi"
for rec in db01:"$DB_IP" fs01:"$FS_IP" app01:"$APP_IP"; do
  name=${rec%%:*}; ip=${rec#*:}
  if ! host -t A "$name.$DOMAIN" 127.0.0.1 &>/dev/null; then
    samba-tool dns add 127.0.0.1 "$DOMAIN" "$name" A "$ip" -U administrator --password="$ADMIN_PASS"
  fi
done

log "korisnici i servisni račun"
mkuser() {  # mkuser <ime> <lozinka> <opis>
  if ! samba-tool user show "$1" &>/dev/null; then
    samba-tool user create "$1" "$2" --description="$3"
  else
    samba-tool user setpassword "$1" --newpassword="$2"
  fi
}
mkuser josip "$JOSIP_PASS" "Josip Gudelj"
mkuser anja "$ANJA_PASS" "Anja Barle"
mkuser svc-app "$SVC_APP_PASS" "Servisni racun aplikacije za narudzbe"
samba-tool user setexpiry svc-app --noexpiry
samba-tool user setexpiry josip --noexpiry
samba-tool user setexpiry anja --noexpiry

# ---------------------------------------------------------------- izvoz za ostale VM-ove
EXP=/home/lab/export
install -d -o lab -g lab "$EXP"
install -o lab -g lab -m 644 ca.crt app01.crt "$EXP/"
install -o lab -g lab -m 600 app01.key "$EXP/"

log "provjera LDAPS-a"
echo | openssl s_client -connect "dc01.$DOMAIN:636" -CAfile ca.crt -verify_return_error 2>/dev/null \
  | grep -q "Verify return code: 0" && log "LDAPS certifikat ispravan" || log "UPOZORENJE: LDAPS provjera nije prošla"
log "dc01 gotov"
