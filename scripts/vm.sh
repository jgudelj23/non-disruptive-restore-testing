#!/usr/bin/env bash
# Pokreće naredbu u virtualki preko guest agenta (radi i za kopije u bubbleu, bez mreže).
#   bash scripts/vm.sh 9104 systemctl status narudzbe
source "$(dirname "$0")/../host/lib.sh"
id=$1; shift
res=$(qm guest exec "$id" --timeout 120 -- bash -c "$*")
echo "$res" | jq -r '."out-data" // empty'
echo "$res" | jq -r '."err-data" // empty' >&2
exit "$(echo "$res" | jq -r '.exitcode // 0')"
