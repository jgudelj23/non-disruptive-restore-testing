#!/usr/bin/env bash
# Klonira produkcijske sustave i test-gw iz predloška i pokreće ih.
source "$(dirname "$0")/lib.sh"

clone() {  # clone <vmid> <ime> <ip> <ram-MB> <onboot>
  local id=$1 name=$2 ip=$3 mem=$4 onboot=$5
  if qm status "$id" &>/dev/null; then log "$name ($id) već postoji"; return; fi
  log "kloniram $name ($id) – $ip, ${mem} MB"
  qm clone 9999 "$id" --name "$name" --full
  # DNS je za početak 1.1.1.1 (za apt); setup skripte ga prebacuju na dc01.
  qm set "$id" --memory "$mem" --ipconfig0 "ip=$ip/24,gw=$GW_IP" \
    --nameserver 1.1.1.1 --searchdomain "$DOMAIN" --onboot "$onboot"
  qm resize "$id" scsi0 +4G
  qm start "$id"
}

clone 101 dc01    "$DC_IP"      1024 1
clone 102 db01    "$DB_IP"      1024 1
clone 103 fs01    "$FS_IP"       512 1
clone 104 app01   "$APP_IP"     1024 1
clone 9000 test-gw "$TGW_TMP_IP" 512 0
log "gotovo – sljedeće: bash host/03-external.sh"
