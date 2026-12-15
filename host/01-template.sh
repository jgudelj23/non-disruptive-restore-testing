#!/usr/bin/env bash
# Debian 13 cloud predložak (VMID 9999) iz kojeg se kloniraju svi sustavi.
source "$(dirname "$0")/lib.sh"

[ -f ~/.ssh/id_ed25519 ] || ssh-keygen -t ed25519 -N '' -f ~/.ssh/id_ed25519 -q
command -v jq >/dev/null || apt-get install -y -q jq

IMG=/var/lib/vz/template/debian-13-genericcloud-amd64.qcow2
if [ ! -f "$IMG" ]; then
  log "preuzimam Debian 13 cloud sliku"
  mkdir -p "$(dirname "$IMG")"
  wget -q --show-progress -O "$IMG" \
    https://cloud.debian.org/images/cloud/trixie/latest/debian-13-genericcloud-amd64.qcow2
fi

if qm status 9999 &>/dev/null; then
  log "predložak 9999 već postoji"; exit 0
fi
log "stvaram predložak 9999"
qm create 9999 --name debian-tpl --memory 1024 --cores 1 --ostype l26 \
  --net0 virtio,bridge=vmbr0 --agent enabled=1 --scsihw virtio-scsi-pci \
  --serial0 socket --vga serial0
qm set 9999 --scsi0 "$STORAGE:0,import-from=$IMG"
qm set 9999 --ide2 "$STORAGE:cloudinit" --boot order=scsi0 \
  --ciuser lab --cipassword "$CONSOLE_PASS" --sshkeys ~/.ssh/id_ed25519.pub
qm template 9999
log "predložak gotov"
