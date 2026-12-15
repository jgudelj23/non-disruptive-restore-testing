#!/usr/bin/env bash
# Zajedničke funkcije za setup skripte unutar virtualki (pokreću se kao root).
set -euo pipefail
LAB_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck disable=SC1091
source "$LAB_ROOT/lab.env"
export DEBIAN_FRONTEND=noninteractive

log() { echo -e "\e[1;34m[$(hostname -s)]\e[0m $*"; }
die() { echo -e "\e[1;31m[$(hostname -s)] GREŠKA:\e[0m $*" >&2; exit 1; }

apt_install() { apt-get update -q; apt-get install -y -q "$@"; }

# Osnovni paketi: guest agent je nužan za automatizaciju (qm guest exec).
base() {
  log "osnovni paketi"
  apt_install qemu-guest-agent curl jq ca-certificates dnsutils
  systemctl start qemu-guest-agent || true
}

# Puno ime (FQDN) i zapis u /etc/hosts; cloud-init ih više ne dira.
set_fqdn() {
  local short=$1 ip=$2
  hostnamectl set-hostname "$short.$DOMAIN"
  mkdir -p /etc/cloud/cloud.cfg.d
  printf 'manage_etc_hosts: false\npreserve_hostname: true\n' > /etc/cloud/cloud.cfg.d/99-lab.cfg
  sed -i "/\b$short\b/d;/^127\.0\.1\.1/d" /etc/hosts
  echo "$ip $short.$DOMAIN $short" >> /etc/hosts
}

# Statički DNS: isključuje systemd-resolved da ništa ne prepisuje resolv.conf.
set_dns() {
  local ns=$1
  if systemctl is-enabled systemd-resolved &>/dev/null; then
    systemctl disable --now systemd-resolved || true
  fi
  rm -f /etc/resolv.conf
  printf 'search %s\nnameserver %s\n' "$DOMAIN" "$ns" > /etc/resolv.conf
}

# Vrijeme s 10.10.10.1 (u produkciji host, u bubbleu test-gw) – Kerberos to traži.
set_ntp() {
  apt_install chrony
  mkdir -p /etc/chrony/sources.d
  echo "server $GW_IP iburst prefer" > /etc/chrony/sources.d/lab.sources
  systemctl restart chrony
}

# CA certifikat laboratorija u sustavsko povjerenje.
trust_lab_ca() {
  install -m 644 "$LAB_ROOT/export/ca.crt" /usr/local/share/ca-certificates/lab-ca.crt
  update-ca-certificates >/dev/null
}

wait_for() {  # wait_for <opis> <sekunde> <naredba...>
  local what=$1 secs=$2; shift 2
  for _ in $(seq "$secs"); do "$@" &>/dev/null && return 0; sleep 1; done
  die "čekao sam $secs s na: $what"
}
