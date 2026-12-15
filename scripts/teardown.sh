#!/usr/bin/env bash
# Uklanja privremeno okruženje oporavka: briše kopije 9101–9104 i gasi test-gw.
source "$(dirname "$0")/../host/lib.sh"
for id in "${PROD_IDS[@]}"; do
  c=$((id + OFF))
  if qm status "$c" &>/dev/null; then
    qm stop "$c" --skiplock 1 >/dev/null 2>&1 || true
    qm destroy "$c" --purge 1 >/dev/null
    log "kopija $c obrisana"
  fi
done
qm status $GW_ID 2>/dev/null | grep -q running && qm shutdown $GW_ID --timeout 60 >/dev/null 2>&1 || qm stop $GW_ID >/dev/null 2>&1 || true
log "privremeno okruženje uklonjeno"
