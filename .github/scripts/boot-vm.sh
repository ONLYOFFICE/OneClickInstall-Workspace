#!/bin/bash
# Boot the test VM from tests/vagrant without provisioning, retrying once: VM boot on shared runners is flaky
# Keep "vagrant" out of this script's path: the retry kills every process whose command line matches it
set -eux

cd "$(dirname "$0")/../../tests/vagrant"

# A retry on this runner can't help if the host doesn't expose VT-x/AMD-V to VirtualBox at all
if ! grep -qE 'vmx|svm' /proc/cpuinfo || ! VBoxManage list hostinfo | grep -qiE '^Processor supports HW virtualization:\s*yes'; then
  echo "::error::This runner host doesn't expose hardware virtualization to VirtualBox, re-run the job for a different host"
  # Show what VirtualBox reported, in case its wording changed and the check above no longer matches
  VBoxManage list hostinfo || true
  exit 1
fi

# Download the box outside the timed boot so a slow download doesn't eat the boot time
vagrant box add --provider virtualbox "${DISTR}/${OS}" ${BOX_VER:+--box-version "$BOX_VER"} || echo "Box download failed or the box is already there, vagrant up will handle it"

boot_vm() {
  timeout --kill-after=60s 20m vagrant up --no-provision --provider=virtualbox
}

boot_vm || {
  echo "VM boot failed or timed out after 20 minutes, retrying..."
  echo "--- host diagnostics ---"
  VBoxManage list hostinfo || true
  sudo dmesg | tail -50 || true
  # Power off first: the VBoxHeadless command line carries the VM name vagrant_*, so pkill below would kill it uncleanly
  for vm_id in $(timeout 60 VBoxManage list runningvms 2>/dev/null | awk -F'"' '$2 ~ /^vagrant_/ {print $2}'); do
    timeout 60 VBoxManage controlvm "$vm_id" poweroff 2>/dev/null || true
  done
  pkill -TERM -f '[v]agrant|[r]uby.*vagrant' || true
  sleep 5
  pkill -KILL -f '[v]agrant|[r]uby.*vagrant' || true
  timeout --kill-after=30s 120 vagrant destroy --force || {
    # A destroy cut short leaves the VM registered and .vagrant pointing at it, so the retry would reuse it
    for vm_id in $(timeout 60 VBoxManage list vms 2>/dev/null | awk -F'"' '$2 ~ /^vagrant_/ {print $2}'); do
      timeout 60 VBoxManage unregistervm "$vm_id" --delete 2>/dev/null || true
    done
    rm -rf .vagrant || true
  }
  boot_vm
}
