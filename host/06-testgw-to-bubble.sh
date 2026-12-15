#!/usr/bin/env bash
# Seli test-gw (9000) s produkcije u bubble: vmbr1 i adresa 10.10.10.1.
# Od sada test-gw nikad više nije na vmbr0.
source "$(dirname "$0")/lib.sh"

log "gasim test-gw"
qm shutdown $GW_ID --timeout 120 || qm stop $GW_ID
NET0=$(qm config $GW_ID | sed -n 's/^net0: //p')
qm set $GW_ID --net0 "${NET0/bridge=vmbr0/bridge=vmbr1}" \
  --ipconfig0 "ip=$GW_IP/24" --nameserver "$DC_IP" --onboot 0
qm config $GW_ID | grep -E '^(net0|ipconfig0)'
log "test-gw je u bubbleu (ugašen; pokreće ga skripta testa)"
