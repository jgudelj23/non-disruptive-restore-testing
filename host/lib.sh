#!/usr/bin/env bash
# Zajedničke funkcije za skripte na Proxmox hostu.
set -euo pipefail
LAB_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
[ -f "$LAB_ROOT/lab.env" ] || { echo "Nema $LAB_ROOT/lab.env – napravi: cp lab.env.example lab.env"; exit 1; }
# shellcheck disable=SC1091
source "$LAB_ROOT/lab.env"
command -v qm >/dev/null || { echo "Ovo se pokreće na Proxmox hostu."; exit 1; }

log() { echo -e "\e[1;32m[host]\e[0m $(date +%T) $*"; }
die() { echo -e "\e[1;31m[host] GREŠKA:\e[0m $*" >&2; exit 1; }

PROD_IDS=(101 102 103 104)       # dc01 db01 fs01 app01 = redoslijed pokretanja
OFF=9000                          # kopija = original + 9000
GW_ID=9000                        # test-gw

# Pokreni naredbu u gostu preko guest agenta (bez mreže) i vrati njezin izlaz.
gexec() { qm guest exec "$@" | jq -r '."out-data" // ""'; }

wait_agent() {
  for _ in $(seq 90); do qm guest cmd "$1" ping &>/dev/null && return 0; sleep 2; done
  die "guest agent u VM $1 ne odgovara"
}
