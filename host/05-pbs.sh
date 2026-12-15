#!/usr/bin/env bash
# Proxmox Backup Server na istom hostu, datastore na drugom disku, backup svaka 2 sata.
source "$(dirname "$0")/lib.sh"

if ! command -v proxmox-backup-manager >/dev/null; then
  log "instaliram Proxmox Backup Server"
  echo "deb http://download.proxmox.com/debian/pbs trixie pbs-no-subscription" \
    > /etc/apt/sources.list.d/pbs.list
  apt-get update -q && apt-get install -y -q proxmox-backup-server
fi

DS=/mnt/datastore/lab
if ! mountpoint -q "$DS"; then
  [ -b "$PBS_DISK" ] || die "nema diska $PBS_DISK (lsblk – drugi disk od 100 GB)"
  if blkid "$PBS_DISK" &>/dev/null && [ "${FORCE:-0}" != 1 ]; then
    die "$PBS_DISK već ima datotečni sustav. Ako je sigurno prazan: FORCE=1 bash host/05-pbs.sh"
  fi
  log "formatiram $PBS_DISK za backupe"
  mkfs.ext4 -q -F "$PBS_DISK"
  mkdir -p "$DS"
  echo "UUID=$(blkid -s UUID -o value "$PBS_DISK") $DS ext4 defaults 0 2" >> /etc/fstab
  mount "$DS"
fi

proxmox-backup-manager datastore list | grep -qw lab \
  || proxmox-backup-manager datastore create lab "$DS"

if ! pvesm status | grep -qw "$PBS_STORE"; then
  FP=$(proxmox-backup-manager cert info | awk '/Fingerprint/{print $NF}')
  read -rsp "Lozinka za root@pam (ista kao za Proxmox): " ROOTPW; echo
  pvesm add pbs "$PBS_STORE" --server 127.0.0.1 --datastore lab \
    --username root@pam --password "$ROOTPW" --fingerprint "$FP"
fi

if ! pvesh get /cluster/backup --output-format json | jq -e '.[] | select(.comment=="lab-backup")' >/dev/null; then
  log "backup posao: 101-104 svaka 2 sata, zadnjih 12"
  pvesh create /cluster/backup --schedule '0/2:00' --storage "$PBS_STORE" \
    --vmid 101,102,103,104 --mode snapshot --prune-backups keep-last=12 \
    --enabled 1 --comment lab-backup
fi

log "prvi backup odmah"
vzdump 101 102 103 104 --storage "$PBS_STORE" --mode snapshot
log "gotovo – sljedeće: bash host/06-testgw-to-bubble.sh"
