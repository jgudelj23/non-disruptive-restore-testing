#!/usr/bin/env bash
# Postavlja sve sustave redom: dc01 → (certifikati) → db01 → fs01 → app01 → test-gw.
# Pojedinačno: bash host/04-deploy.sh app01
source "$(dirname "$0")/lib.sh"

SSH=(ssh -o StrictHostKeyChecking=accept-new -o ConnectTimeout=5 -o LogLevel=ERROR)

wait_ssh() {
  log "čekam SSH na $1"
  for _ in $(seq 90); do "${SSH[@]}" "lab@$1" true 2>/dev/null && return 0; sleep 5; done
  die "$1 ne odgovara na SSH (provjeri u Proxmoxu da je VM upaljen)"
}

push() {  # kopira cijeli paket u /tmp/restore-lab na VM
  tar -C "$LAB_ROOT" --exclude='./reports' -czf - . \
    | "${SSH[@]}" "lab@$1" 'rm -rf /tmp/restore-lab && mkdir -p /tmp/restore-lab && tar -xzf - -C /tmp/restore-lab'
}

step() {  # step <mapa-sa-setup.sh> <ip>
  log "===== $1 ($2) ====="
  wait_ssh "$2"
  "${SSH[@]}" "lab@$2" 'cloud-init status --wait >/dev/null 2>&1 || true'
  push "$2"
  "${SSH[@]}" "lab@$2" "sudo bash /tmp/restore-lab/$1/setup.sh"
}

fetch_certs() {
  log "dohvaćam CA i certifikat app01 s dc01"
  mkdir -p "$LAB_ROOT/export"
  scp -q -o StrictHostKeyChecking=accept-new "lab@$DC_IP:/home/lab/export/*" "$LAB_ROOT/export/"
}

case "${1:-all}" in
  dc01)   step dc01 "$DC_IP"; fetch_certs ;;
  db01)   step db01 "$DB_IP" ;;
  fs01)   step fs01 "$FS_IP" ;;
  app01)  step app01 "$APP_IP" ;;
  testgw) step testgw "$TGW_TMP_IP" ;;
  all)
    step dc01 "$DC_IP"; fetch_certs
    step db01 "$DB_IP"
    step fs01 "$FS_IP"
    step app01 "$APP_IP"
    step testgw "$TGW_TMP_IP"
    log "sve postavljeno – otvori https://$APP_IP (prijava josip) · sljedeće: bash host/05-pbs.sh"
    ;;
  *) die "nepoznat korak: $1 (dc01|db01|fs01|app01|testgw|all)" ;;
esac
