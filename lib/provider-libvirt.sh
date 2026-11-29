#!/usr/bin/env bash
# PROVIDER=libvirt: a k3s VM managed with libvirt (qemu:///system), on this
# machine (LIBVIRT_HOST empty) or on the SSH destination LIBVIRT_HOST. Sourced
# by lib/provider.sh (source that file, not this one); do not execute.
#
# With LIBVIRT_HOST set, every libvirt command (virsh, virt-install,
# cloud-localds, the image download) runs on that host over ssh, and the VM is
# on that host's libvirt network, which this machine cannot reach. So:
#   - ssh to the VM jumps through LIBVIRT_HOST (ssh -J);
#   - the Kubernetes API is reached through an SSH local port-forward,
#     127.0.0.1:<port> here -> <vm-ip>:6443 via LIBVIRT_HOST, held open by a
#     background ssh (lib/provider-libvirt-tunnel.sh). The port (the first
#     free one from 16443 on) is kept in .state/api-port. cluster-up starts
#     the forward again if it is gone (after a reboot, say); cluster-down
#     stops it.
# Locally, the kubeconfig points straight at https://<vm-ip>:6443.
#
# The domain's title is the marker kinference-playground (virt-install
# --metadata title=...). The guest image, cloud-init and volume steps are in
# lib/provider-libvirt-vm.sh.

LIBVIRT_URI=qemu:///system
LIBVIRT_NET=default
# The login user cloud-init creates in the VM.
LIBVIRT_VM_USER=kpg
# Waits (VM address, ssh to the VM): tries and seconds between them.
LIBVIRT_RETRIES="${LIBVIRT_RETRIES:-60}"
LIBVIRT_RETRY_DELAY="${LIBVIRT_RETRY_DELAY:-5}"

# _lv_q <word>...: print the words shell-quoted, for a remote command line.
_lv_q() { printf '%q ' "$@"; }

_lv_where() {
  if [ -n "$LIBVIRT_HOST" ]; then printf 'LIBVIRT_HOST %s' "$LIBVIRT_HOST"; else printf 'this machine'; fi
}

# _lv_host <command>...: run a command where libvirt runs. stdin passes through.
_lv_host() {
  if [ -n "$LIBVIRT_HOST" ]; then
    ssh -o BatchMode=yes -- "$LIBVIRT_HOST" "$(_lv_q "$@")"
  else
    "$@"
  fi
}

_virsh() { _lv_host virsh -c "$LIBVIRT_URI" "$@"; }

# _libvirt_mib <n>GiB: print the size in MiB (virt-install --memory takes MiB).
_libvirt_mib() {
  local n
  n="$(_provider_gib "$1")" || exit 1
  printf '%s\n' "$((n * 1024))"
}

# _lv_domain: print "<state>\t<title>" for VM_NAME, or nothing if no such
# domain exists.
_lv_domain() {
  local names state title
  names="$(_virsh list --all --name)" || die "cannot list libvirt domains on $(_lv_where) (virsh -c $LIBVIRT_URI list)"
  grep -Fxq -- "$VM_NAME" <<<"$names" || return 0
  state="$(_virsh domstate "$VM_NAME")" || die "virsh domstate $VM_NAME failed on $(_lv_where)"
  title="$(_virsh desc --title "$VM_NAME")" || die "virsh desc --title $VM_NAME failed on $(_lv_where)"
  printf '%s\t%s\n' "$(printf '%s' "$state" | head -n 1)" "$(printf '%s' "$title" | head -n 1)"
}

# _libvirt_install_args <pool> <ARM64|AMD64>: set LIBVIRT_INSTALL_ARGS to the
# virt-install arguments for VM_NAME.
_libvirt_install_args() {
  local pool="$1" arch="$2" mib
  mib="$(_libvirt_mib "$VM_MEMORY")" || exit 1
  LIBVIRT_INSTALL_ARGS=(--connect "$LIBVIRT_URI" --name "$VM_NAME"
    --metadata "title=$PLAYGROUND_MARKER"
    --memory "$mib" --vcpus "$VM_CPUS"
    --disk "vol=$pool/$VM_NAME.qcow2,bus=virtio"
    --disk "vol=$pool/$VM_NAME-seed.iso,device=cdrom"
    --os-variant ubuntu24.04
    --network "network=$LIBVIRT_NET,model=virtio"
    --graphics none --import --noautoconsole)
  # An arm64 guest has no BIOS; it boots with UEFI firmware.
  if [ "$arch" = ARM64 ]; then LIBVIRT_INSTALL_ARGS+=(--boot uefi); fi
}

# _lv_vm_ip: wait for the VM's IPv4 address from the network's DHCP lease.
_lv_vm_ip() {
  local i out ip
  for ((i = 0; i < LIBVIRT_RETRIES; i++)); do
    out="$(_virsh domifaddr "$VM_NAME" --source lease)" || die "virsh domifaddr $VM_NAME failed on $(_lv_where)"
    ip="$(awk '$3 == "ipv4" {split($4, a, "/"); print a[1]; exit}' <<<"$out")"
    if [ -n "$ip" ]; then printf '%s\n' "$ip"; return 0; fi
    sleep "$LIBVIRT_RETRY_DELAY"
  done
  die "timed out waiting for $VM_NAME to get an IPv4 address on libvirt network $LIBVIRT_NET; check: virsh -c $LIBVIRT_URI console $VM_NAME (on $(_lv_where))"
}

# shellcheck source=lib/provider-libvirt-tunnel.sh
source "$_PROVIDER_LIB/provider-libvirt-tunnel.sh"
# shellcheck source=lib/provider-libvirt-vm.sh
source "$_PROVIDER_LIB/provider-libvirt-vm.sh"

libvirt_up() {
  local info state marker ip demo
  if [ -n "$LIBVIRT_HOST" ]; then need ssh ssh-keygen; else need virsh virt-install cloud-localds ssh ssh-keygen; fi
  _provider_pins
  demo="$(_provider_demo_dir)" || exit 1
  info="$(_lv_domain)" || exit 1
  if [ -z "$info" ]; then
    _lv_create
  else
    IFS=$'\t' read -r state marker <<<"$info"
    _provider_require_marker "libvirt domain" "$marker"
    case "$state" in
      running) log "libvirt VM $VM_NAME is already running on $(_lv_where); reusing it" ;;
      "shut off")
        log "starting the stopped libvirt VM $VM_NAME"
        _virsh start "$VM_NAME" >/dev/null || die "virsh start $VM_NAME failed on $(_lv_where)" ;;
      *) die "libvirt VM $VM_NAME is in state '$state'; run cluster-down, then cluster-up" ;;
    esac
  fi
  ip="$(_lv_vm_ip)" || exit 1
  _lv_wait_guest "$ip"
  log "installing k3s $INSTALL_K3S_VERSION in $VM_NAME (skipped if already installed)"
  _lv_guest "$ip" sudo env "INSTALL_K3S_VERSION=$INSTALL_K3S_VERSION" bash -s < "$demo/cluster/install-k3s.sh" ||
    die "installing k3s in $VM_NAME failed; see the messages above"
  if [ -n "$LIBVIRT_HOST" ]; then
    _lv_tunnel_start "$ip"
    _lv_guest "$ip" sudo cat /etc/rancher/k3s/k3s.yaml </dev/null |
      _provider_write_kubeconfig "https://127.0.0.1:$LIBVIRT_API_PORT"
  else
    _lv_guest "$ip" sudo cat /etc/rancher/k3s/k3s.yaml </dev/null | _provider_write_kubeconfig "https://$ip:6443"
  fi
  state="$(_provider_state_dir)" || exit 1
  log "cluster ready: KUBECONFIG=$state/kubeconfig kubectl --context $PLAYGROUND_CONTEXT get nodes"
}

libvirt_down() {
  local info state marker pool state_dir
  if [ -n "$LIBVIRT_HOST" ]; then need ssh; else need virsh; fi
  info="$(_lv_domain)" || exit 1
  if [ -z "$info" ]; then
    log "no libvirt VM named $VM_NAME on $(_lv_where)"
    # Volumes this checkout recorded but never attached (virt-install failed).
    if _lv_vols_recorded_any; then
      pool="$(_lv_pool)" || exit 1
      _lv_delete_volumes "$pool" recorded-only
    fi
  else
    IFS=$'\t' read -r state marker <<<"$info"
    _provider_require_marker "libvirt domain" "$marker"
    log "deleting libvirt VM $VM_NAME on $(_lv_where)"
    if [ "$state" != "shut off" ]; then
      _virsh destroy "$VM_NAME" >/dev/null || die "virsh destroy $VM_NAME failed on $(_lv_where)"
    fi
    _virsh undefine "$VM_NAME" --remove-all-storage --nvram >/dev/null ||
      die "virsh undefine $VM_NAME failed on $(_lv_where)"
    # undefine removed the domain's own disks. Any same-named volume left is
    # not the domain's; delete it only if this checkout created it.
    pool="$(_lv_pool)" || exit 1
    _lv_delete_volumes "$pool" recorded-only
  fi
  if [ -n "$LIBVIRT_HOST" ]; then _lv_tunnel_stop; fi
  _provider_remove_kubeconfig
  state_dir="$(_provider_state_dir)" || exit 1
  rm -f "$state_dir/api-port" "$state_dir/libvirt-volumes"
}
