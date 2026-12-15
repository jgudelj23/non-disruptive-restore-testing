#!/usr/bin/env bash
# Automatizirani test oporavka cijele poslovne usluge (razina 5), bez prekida produkcije:
# izolacija → restore → konfiguracija → validacija → dokazi → uklanjanje.
#
#   bash scripts/run_restore_test.sh            # cijeli tijek
#   KEEP=1 bash scripts/run_restore_test.sh     # kopije ostaju upaljene (za kvarove i ručni pregled)
source "$(dirname "$0")/../host/lib.sh"

RUN_ID=$(date +%Y%m%d-%H%M%S)
OUT="$LAB_ROOT/reports/$RUN_ID"; mkdir -p "$OUT"
exec > >(tee -a "$OUT/log.txt") 2>&1
now() { date +%s; }
cleanup() {
  [ "${KEEP:-0}" = 1 ] && { log "KEEP=1 – kopije ostaju upaljene (ukloni: bash scripts/teardown.sh)"; return; }
  bash "$LAB_ROOT/scripts/teardown.sh"
}
trap cleanup EXIT

log "TEST $RUN_ID"
T0=$(now)

# 1. izolacija prije početka
for id in "${PROD_IDS[@]}"; do
  qm status $((id + OFF)) &>/dev/null && die "kopija $((id + OFF)) već postoji – prvo bash scripts/teardown.sh"
done
ports=$(bridge link show master vmbr1 2>/dev/null | grep -v ' tap' || true)
[ -z "$ports" ] || die "vmbr1 ima port koji nije virtualka: $ports"
ip -4 addr show vmbr1 | grep -q inet && die "vmbr1 ima IP adresu na hostu – bubble nije izoliran"
qm config $GW_ID | grep -q 'bridge=vmbr1' || die "test-gw nije na vmbr1"
log "izolacija u redu: vmbr1 bez porta i bez IP-a na hostu"

PROD_MAX=$(curl -sk -u "josip:$JOSIP_PASS" "https://$APP_IP/api/orders?limit=1" | jq -r '.[0].id // empty')
log "produkcija radi, zadnja narudžba #${PROD_MAX:-?}"

# 2. restore najnovije točke oporavka
echo "vmid,kopija,volid,backup_vrijeme" > "$OUT/recovery_points.csv"
for id in "${PROD_IDS[@]}"; do
  read -r vol ctime < <(pvesh get "/nodes/$(hostname)/storage/$PBS_STORE/content" --content backup \
      --vmid "$id" --output-format json | jq -r 'sort_by(.ctime) | last | "\(.volid) \(.ctime)"')
  [ -n "$vol" ] && [ "$vol" != null ] || die "nema backupa za $id"
  log "restore $id → $((id + OFF)) iz $vol ($(date -d @"$ctime" '+%F %T'))"
  echo "$id,$((id + OFF)),$vol,$(date -d @"$ctime" '+%F %T')" >> "$OUT/recovery_points.csv"
  qmrestore "$vol" $((id + OFF)) --storage "$STORAGE" >/dev/null
  NET0=$(qm config $((id + OFF)) | sed -n 's/^net0: //p')
  # ime i MAC ostaju isti: promjena bi natjerala cloud-init da kopiju tretira kao novi stroj
  qm set $((id + OFF)) --net0 "${NET0/bridge=vmbr0/bridge=vmbr1}" --onboot 0 >/dev/null
  qm config $((id + OFF)) | grep -q 'bridge=vmbr1' || die "kopija $((id + OFF)) nije na vmbr1"
  OLDEST=${OLDEST:-$ctime}; [ "$ctime" -lt "$OLDEST" ] && OLDEST=$ctime
done
T_RESTORE=$(now)
log "restore gotov za $((T_RESTORE - T0)) s"

# 3. pokretanje redom i konfiguracija kopija
qm start $GW_ID; wait_agent $GW_ID
for id in "${PROD_IDS[@]}"; do
  qm start $((id + OFF)); wait_agent $((id + OFF))
done
gexec $((104 + OFF)) -- systemctl stop orders-sync.timer >/dev/null
log "kopije upaljene, orders-sync.timer u kopiji app01 isključen"

# 4. funkcionalni testovi na test-gw
gexec $GW_ID --timeout 600 -- /opt/rt/venv/bin/python /opt/rt/tests.py "$RUN_ID" > "$OUT/tests.json"
T_FUNC=$(now)
jq -r '.checks[] | "  \(if .ok then "OK " else "PAD" end)  \(.name): \(.detail)"' "$OUT/tests.json"

# 5. dokaz izolacije: ništa s oznakom ovog testa nije stiglo u produkciju
PROD_MAILS=$(curl -s "http://$GW_IP:8025/api/v1/search?query=RT-$RUN_ID" | jq '.messages | length')
PROD_CALLS=$(grep -c "RT-$RUN_ID" /var/log/partner-api.log || true)
PROD_OK=$(curl -sk -o /dev/null -w '%{http_code}' -u "josip:$JOSIP_PASS" "https://$APP_IP/api/me")
ISO=false; [ "$PROD_MAILS" = 0 ] && [ "$PROD_CALLS" = 0 ] && ISO=true
log "izolacija: produkcijski Mailpit $PROD_MAILS poruka, partnerski API $PROD_CALLS poziva; produkcija HTTP $PROD_OK"

# 6. izvještaj
COPY_MAX=$(jq -r '.latest_before_test.id // empty' "$OUT/tests.json")
jq -n --arg run "$RUN_ID" \
  --argjson restore_s $((T_RESTORE - T0)) --argjson functional_s $((T_FUNC - T0)) \
  --arg rpo_point "$(date -d @"$OLDEST" '+%F %T')" --argjson rpo_age_s $((T0 - OLDEST)) \
  --arg prod_max "${PROD_MAX:-}" --arg copy_max "${COPY_MAX:-}" \
  --argjson isolated "$ISO" --argjson prod_mails "${PROD_MAILS:-0}" --argjson prod_calls "${PROD_CALLS:-0}" \
  --arg prod_http "$PROD_OK" --slurpfile t "$OUT/tests.json" '
  {run_id: $run,
   recovery_point: $rpo_point, recovery_point_age_s: $rpo_age_s,
   restore_duration_s: $restore_s, functional_recovery_s: $functional_s,
   data_loss_orders: (if ($prod_max != "" and $copy_max != "") then (($prod_max|tonumber) - ($copy_max|tonumber)) else null end),
   production_unaffected: {isolated: $isolated, prod_mailpit_hits: $prod_mails, prod_partner_hits: $prod_calls, prod_http: $prod_http},
   functional_ok: $t[0].ok, tests: $t[0]}' > "$OUT/report.json"

log "IZVJEŠTAJ: $OUT/report.json"
jq '{recovery_point, recovery_point_age_s, restore_duration_s, functional_recovery_s, data_loss_orders, production_unaffected, functional_ok}' "$OUT/report.json"
