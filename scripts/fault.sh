#!/usr/bin/env bash
# Kontrolirani kvarovi – samo nad kopijama u bubbleu (prije toga: KEEP=1 bash scripts/run_restore_test.sh).
#   bash scripts/fault.sh inject k1|k2|k3
#   bash scripts/fault.sh fix    k1|k2|k3
#   bash scripts/fault.sh test               # ponovi funkcionalne testove nad kopijama
source "$(dirname "$0")/../host/lib.sh"
DC=$((101 + OFF)); APP=$((104 + OFF))
for v in $DC $APP $GW_ID; do qm status "$v" 2>/dev/null | grep -q running || die "VM $v ne radi – prvo KEEP=1 bash scripts/run_restore_test.sh"; done
vm() { bash "$LAB_ROOT/scripts/vm.sh" "$@"; }

case "${1:-} ${2:-}" in
  "inject k1")
    log "K1: pogrešna lozinka servisnog računa u kopiji app01"
    vm $APP "sed -i 's|^LDAP_BIND_PASSWORD=.*|LDAP_BIND_PASSWORD=pogresna-lozinka|' /etc/narudzbe/app.env && systemctl restart narudzbe" ;;
  "fix k1")
    log "K1 ispravak: ispravna lozinka i restart"
    vm $APP "sed -i 's|^LDAP_BIND_PASSWORD=.*|LDAP_BIND_PASSWORD=$SVC_APP_PASS|' /etc/narudzbe/app.env && systemctl restart narudzbe" ;;
  "inject k2")
    log "K2: brišem privatni ključ certifikata u kopiji app01"
    vm $APP "rm -f /etc/ssl/private/app01.key; systemctl restart nginx" || true
    vm $APP "systemctl is-active nginx; journalctl -u nginx -n 5 --no-pager" || true ;;
  "fix k2")
    log "K2 ispravak: novi ključ i certifikat s CA na kopiji dc01"
    vm $DC "cd /root/ca && openssl req -newkey rsa:2048 -nodes -keyout app01.key -out app01.csr -subj /CN=app01.$DOMAIN 2>/dev/null && openssl x509 -req -in app01.csr -CA ca.crt -CAkey ca.key -CAcreateserial -out app01.crt -days 365 -extfile app01.ext 2>/dev/null"
    vm $DC "cat /root/ca/app01.key" | qm guest exec $APP --pass-stdin 1 -- bash -c 'cat > /etc/ssl/private/app01.key && chmod 600 /etc/ssl/private/app01.key' >/dev/null
    vm $DC "cat /root/ca/app01.crt" | qm guest exec $APP --pass-stdin 1 -- bash -c 'cat > /etc/ssl/certs/app01.crt' >/dev/null
    vm $APP "systemctl restart nginx && systemctl is-active nginx" ;;
  "inject k3")
    log "K3: brišem DNS zapis db01 na kopiji dc01"
    vm $DC "samba-tool dns delete 127.0.0.1 $DOMAIN db01 A $DB_IP -U administrator --password='$ADMIN_PASS'" ;;
  "fix k3")
    log "K3 ispravak: vraćam DNS zapis db01"
    vm $DC "samba-tool dns add 127.0.0.1 $DOMAIN db01 A $DB_IP -U administrator --password='$ADMIN_PASS'" ;;
  "test "*)
    RUN_ID="ponovljeni-$(date +%H%M%S)"
    OUT="$LAB_ROOT/reports/$RUN_ID"; mkdir -p "$OUT"
    log "ponavljam testove ($RUN_ID)"
    gexec $GW_ID --timeout 600 -- /opt/rt/venv/bin/python /opt/rt/tests.py "$RUN_ID" | tee "$OUT/tests.json" \
      | jq -r '.checks[] | "  \(if .ok then "OK " else "PAD" end)  \(.name): \(.detail)"'
    log "rezultat: $OUT/tests.json" ;;
  *) die "upotreba: fault.sh inject|fix k1|k2|k3  ili  fault.sh test" ;;
esac
