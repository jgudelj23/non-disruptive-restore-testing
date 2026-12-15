#!/usr/bin/env bash
# fs01: Samba share "racuni" kao član domene LAB.
source "$(dirname "$0")/../common/common.sh"

base
set_fqdn fs01 "$FS_IP"
set_dns "$DC_IP"
set_ntp
log "Samba član domene"
apt_install samba winbind libnss-winbind libpam-winbind krb5-user smbclient acl

cat > /etc/krb5.conf <<EOF
[libdefaults]
    default_realm = $REALM
    dns_lookup_realm = false
    dns_lookup_kdc = true
EOF

cat > /etc/samba/smb.conf <<EOF
[global]
    workgroup = $WORKGROUP
    realm = $REALM
    security = ADS
    kerberos method = secrets and keytab
    winbind use default domain = yes
    winbind refresh tickets = yes
    template shell = /bin/bash
    idmap config * : backend = tdb
    idmap config * : range = 3000-7999
    idmap config $WORKGROUP : backend = rid
    idmap config $WORKGROUP : range = 10000-999999
    vfs objects = acl_xattr
    map acl inherit = yes

[racuni]
    path = /srv/racuni
    read only = no
    valid users = svc-app josip anja
    create mask = 0660
    directory mask = 2770
EOF

if ! net ads testjoin &>/dev/null; then
  log "pridruživanje domeni"
  net ads join -U "administrator%$ADMIN_PASS"
fi

sed -i -E '/^(passwd|group):/{/winbind/!s/$/ winbind/}' /etc/nsswitch.conf
systemctl disable --now nmbd 2>/dev/null || true
systemctl enable smbd winbind
systemctl restart winbind smbd
wait_for "winbind vidi svc-app" 60 getent passwd svc-app

install -d /srv/racuni /srv/racuni-restore
chown "svc-app:domain users" /srv/racuni
chmod 2770 /srv/racuni
log "fs01 gotov (share //fs01.$DOMAIN/racuni)"
