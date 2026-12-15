#!/usr/bin/env bash
# Ručni restore odabranih sustava u bubble – za razine 2–4.
#   bash scripts/restore_only.sh 102            # razina 2: samo baza
#   bash scripts/restore_only.sh 104            # razina 3: samo aplikacija
#   bash scripts/restore_only.sh 102 104 gw     # razina 4: aplikacija + baza + test-gw
# Uklanjanje: bash scripts/teardown.sh
source "$(dirname "$0")/../host/lib.sh"
[ $# -gt 0 ] || die "navedi VMID-ove (101 dc01, 102 db01, 103 fs01, 104 app01) i po želji gw"

for id in "$@"; do
  [ "$id" = gw ] && continue
  T0=$(date +%s)
  read -r vol ctime < <(pvesh get "/nodes/$(hostname)/storage/$PBS_STORE/content" --content backup \
      --vmid "$id" --output-format json | jq -r 'sort_by(.ctime) | last | "\(.volid) \(.ctime)"')
  log "restore $id → $((id + OFF)) iz $vol (backup $(date -d @"$ctime" '+%F %T'))"
  qmrestore "$vol" $((id + OFF)) --storage "$STORAGE" >/dev/null
  NET0=$(qm config $((id + OFF)) | sed -n 's/^net0: //p')
  qm set $((id + OFF)) --net0 "${NET0/bridge=vmbr0/bridge=vmbr1}" --onboot 0 >/dev/null
  qm start $((id + OFF))
  log "trajanje restorea $((id + OFF)): $(( $(date +%s) - T0 )) s"
done
for id in "$@"; do
  if [ "$id" = gw ]; then qm start $GW_ID; wait_agent $GW_ID; else wait_agent $((id + OFF)); fi
done
log "upaljeno. Naredbe u kopiji: bash scripts/vm.sh <vmid> <naredba>, npr. bash scripts/vm.sh 9102 sudo -u postgres psql -d narudzbe -c 'SELECT max(id), max(created_at) FROM orders'"
