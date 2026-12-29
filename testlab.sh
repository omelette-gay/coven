#!/bin/bash
# Creates and runs the testlab: a Rocky Linux VM in Hyper-V, made from Rocky's cloud image. Run it from WSL. See
# docs/adr/016-run-the-testlab-from-rockys-cloud-image-in-hyper-v.md.
#
# This only gets as far as a VM we can SSH in to. Ansible configures everything on it.

set -euo pipefail

vm_name=coven-testlab
vm_ip=192.168.57.100 # also in testlab/inventory/host_vars/tiffany, bootstrap-auth.sh and coven/platform/dns.tf
vm_memory_mb=14336
vm_cpus=2
vm_disk_gb=100 # the most it can grow to, not what it takes up
ssh_key=~/.ssh/coven-testlab

# Renovate can't update the checksum, so update these by hand, from the image's .CHECKSUM file on dl.rockylinux.org
rocky_version=9.9
image=Rocky-9-GenericCloud-Base-9.9-20261112.0.x86_64.qcow2
image_sha256=4f88f4209de50813d8054ab97309e7169a580206a0c4ea04f375d36c4846d50e

repo=$(cd "$(dirname "$0")" && pwd)
cache=${XDG_CACHE_HOME:-$HOME/.cache}/coven-testlab

usage() {
  cat >&2 <<EOF
usage: $0 [up|down|reboot|destroy|ssh]

  up       start the VM, creating it first if there isn't one
  down     shut the VM down
  reboot   restart the VM
  destroy  delete the VM and everything on it
  ssh      open a shell on the VM, or run the command that follows
EOF
  exit 1
}

die() {
  echo "$*" >&2
  exit 1
}

vm_ssh() {
  ssh -i "$ssh_key" -o IdentitiesOnly=yes -o StrictHostKeyChecking=accept-new -o ConnectTimeout=5 "testlab@$vm_ip" "$@"
}

ssh_is_up() {
  timeout 1 bash -c "exec 3<>/dev/tcp/$vm_ip/22" 2>/dev/null
}

check_login() {
  local output
  for _ in $(seq 10); do
    output=$(vm_ssh -o BatchMode=yes true 2>&1) && return
    # Something else can have the VM's address, such as a testlab from when we used Vagrant
    [[ $output != *"Permission denied"* && $output != *"Host key verification failed"* ]] ||
      die "$output
The machine at $vm_ip didn't let us log in with $ssh_key. If it's an old testlab made with Vagrant, delete it with: $0 destroy"
    # sshd drops our connections for a few seconds after several failed logins
    sleep 3
  done
  die "$output
Couldn't log in to the VM"
}

wait_for_ssh() {
  echo "Waiting for the VM to accept SSH..."
  for _ in $(seq 90); do
    ssh_is_up && return
    sleep 1
  done
  die "The VM hasn't come up. Look at its console in Hyper-V Manager."
}

check_vm_dir() {
  [ -n "${TESTLAB_DIR:-}" ] || die "Set TESTLAB_DIR to a folder on a Windows drive to keep the VM in. For example, add this to ~/.bash_profile, or ~/.profile if you don't have one:

  export TESTLAB_DIR=/mnt/c/coven-testlab"
  TESTLAB_DIR=${TESTLAB_DIR%/} # Windows would read a trailing \ before a quote as escaping it
  mkdir -p "$TESTLAB_DIR"
  [[ $(wslpath -w "$TESTLAB_DIR") =~ ^[A-Za-z]:\\. ]] || die "TESTLAB_DIR must be a folder on a Windows drive, e.g. /mnt/c/coven-testlab"
}

# Controlling Hyper-V needs admin, so this opens a prompt in Windows
hyperv() {
  local dir log status=0
  dir=$(wslpath -w "$TESTLAB_DIR")
  dir=${dir//\'/\'\'}
  log=$TESTLAB_DIR/hyperv.log
  cp "$repo/testlab/vm/hyperv.ps1" "$TESTLAB_DIR/hyperv.ps1"
  rm -f "$log"
  echo "Asking Windows for admin access to Hyper-V..."
  powershell.exe -NoProfile -Command "
    \$ErrorActionPreference = 'Stop'
    \$arguments = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File \"$dir\\hyperv.ps1\" -Action $1 -Name $vm_name -Dir \"$dir\"' +
      ' -MemoryMB $vm_memory_mb -Cpus $vm_cpus -DiskGB $vm_disk_gb'
    try { \$p = Start-Process powershell.exe -Verb RunAs -WindowStyle Hidden -Wait -PassThru -ArgumentList \$arguments }
    catch { Write-Output \$_.Exception.Message; exit 1 }
    exit \$p.ExitCode" || status=$?
  [ ! -f "$log" ] || tr -d '\r' <"$log"
  [ "$status" -eq 0 ] || die "Hyper-V: $1 failed"
}

download_image() {
  mkdir -p "$cache"
  if ! echo "$image_sha256  $cache/$image" | sha256sum --check --status 2>/dev/null; then
    echo "Downloading $image..."
    # Rocky moves each release to its vault when the next one comes out
    local area=pub
    curl -fsIL -o /dev/null "https://dl.rockylinux.org/pub/rocky/$rocky_version/images/x86_64/$image" || area=vault
    curl -fL --progress-bar -o "$cache/$image.part" \
      "https://dl.rockylinux.org/$area/rocky/$rocky_version/images/x86_64/$image"
    echo "$image_sha256  $cache/$image.part" | sha256sum --check --status || die "$image doesn't match its checksum"
    mv "$cache/$image.part" "$cache/$image"
  fi
}

prepare_disks() {
  command -v qemu-img >/dev/null || die "qemu-img isn't installed. Run: sudo apt install qemu-utils"
  download_image

  [ -f "$ssh_key" ] || ssh-keygen -q -t ed25519 -N '' -C coven-testlab -f "$ssh_key"

  echo "Preparing the VM's disks..."
  uv run --project "$repo" "$repo/testlab/vm/make-seed.py" --ip "$vm_ip" --ssh-key "$ssh_key.pub" "$TESTLAB_DIR/seed.iso"
  qemu-img convert -O vhdx -o subformat=dynamic "$cache/$image" "$TESTLAB_DIR/disk.vhdx.part"
  mv "$TESTLAB_DIR/disk.vhdx.part" "$TESTLAB_DIR/disk.vhdx"
  # a new VM has a new host key
  ssh-keygen -R "$vm_ip" >/dev/null 2>&1 || true
}

up() {
  if ssh_is_up; then
    check_login
    echo "The testlab is already up"
    return
  fi

  check_vm_dir
  [ -f "$TESTLAB_DIR/disk.vhdx" ] || prepare_disks
  hyperv up
  wait_for_ssh
  check_login
  vm_ssh cloud-init status --wait >/dev/null || die "cloud-init failed. See: $0 ssh cloud-init status --long"

  if vm_ssh test -e /etc/systemd/system/k3s.service; then
    echo "The testlab is up. Vault will need unsealing (see docs/vault.md)"
  else
    echo "The testlab is up, and needs setting up. See docs/bootstrapping.md"
  fi
}

down() {
  if ! ssh_is_up; then
    echo "The testlab is already down"
    return
  fi
  check_login
  # The connection drops as it shuts down, which ssh reports as an error
  vm_ssh sudo systemctl poweroff || true
  echo "Waiting for the VM to shut down..."
  for _ in $(seq 180); do
    if ! ping -c 1 -W 1 "$vm_ip" >/dev/null 2>&1; then
      echo "The testlab is down"
      return
    fi
    sleep 1
  done
  die "The VM is still running. Look at its console in Hyper-V Manager."
}

reboot() {
  ssh_is_up || die "The testlab isn't up. Start it with: $0 up"
  check_login
  local before after
  before=$(vm_ssh cat /proc/sys/kernel/random/boot_id)
  vm_ssh sudo systemctl reboot || true
  echo "Waiting for the VM to restart..."
  for _ in $(seq 240); do
    sleep 1
    if ssh_is_up && after=$(vm_ssh cat /proc/sys/kernel/random/boot_id 2>/dev/null) && [ "$after" != "$before" ]; then
      echo "The testlab is up. Vault will need unsealing (see docs/vault.md)"
      return
    fi
  done
  die "The VM hasn't come back up. Look at its console in Hyper-V Manager."
}

destroy() {
  check_vm_dir
  local answer
  read -r -p "Delete the $vm_name VM and everything on it? [y/N] " answer
  [ "$answer" = y ] || die "Not deleting anything"
  hyperv destroy
  rm -f "$TESTLAB_DIR"/{disk.vhdx,disk.vhdx.part,seed.iso,hyperv.ps1,hyperv.log}
  echo "The testlab's Terraform state still describes the old VM. Delete testlab/*/terraform.tfstate* before setting up a new one"
}

[ $# -ge 1 ] || usage
case "$1" in
  up | down | reboot | destroy)
    [ $# -eq 1 ] || usage
    "$1"
    ;;
  ssh)
    shift
    vm_ssh "$@"
    ;;
  *) usage ;;
esac
