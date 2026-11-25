#!/usr/bin/env bash
# libvirt provider: guest image, cloud-init seed, volumes and ssh to the VM.
# Sourced by lib/provider-libvirt.sh; do not execute.
#
# Image: the pinned Ubuntu image for the libvirt host's architecture
# (uname -m there), downloaded once and checked against its pinned sha256.
# It is cached in .state/images here, or in ~/.cache/kinference-playground/images
# on LIBVIRT_HOST.
# Login: a key pair made for the playground in .state/ssh/ (cloud-init puts the
# public key on the user kpg in the VM).

# _lv_pool: print the storage pool for the VM's volumes. It is called
# 'default' on some distributions and 'images' on others.
_lv_pool() {
  local p pools
  for p in default images; do
    if _virsh pool-info "$p" >/dev/null 2>&1; then printf '%s\n' "$p"; return 0; fi
  done
  pools="$(_virsh pool-list --name)" || die "virsh pool-list failed on $(_lv_where)"
  p="$(grep -m 1 . <<<"$pools" || true)"
  [ -n "$p" ] || die "no libvirt storage pool on $(_lv_where); create one (for example: virsh pool-define-as default dir --target /var/lib/libvirt/images)"
  printf '%s\n' "$p"
}

# _lv_delete_volumes <pool>: delete the VM's disk and seed volumes if present.
_lv_delete_volumes() {
  local pool="$1" vols v
  vols="$(_virsh vol-list --pool "$pool" --name)" || die "virsh vol-list --pool $pool failed on $(_lv_where)"
  for v in "$VM_NAME.qcow2" "$VM_NAME-seed.iso"; do
    if grep -Fxq -- "$v" <<<"$vols"; then
      _virsh vol-delete --pool "$pool" "$v" >/dev/null || die "virsh vol-delete $v failed on $(_lv_where)"
    fi
  done
}

# _lv_sha256 <file>: print the sha256 of a file where libvirt runs.
_lv_sha256() {
  local out
  out="$(_lv_host sha256sum "$1")" || die "sha256sum $1 failed on $(_lv_where)"
  printf '%s\n' "${out%% *}"
}

# _lv_image <AMD64|ARM64>: download and verify the guest image if needed; set
# LIBVIRT_BASE_IMAGE to its path where libvirt runs.
_lv_image() {
  local cache file got
  _provider_image "$1"
  if [ -n "$LIBVIRT_HOST" ]; then
    cache="$(_lv_host sh -c 'echo "$HOME"')" || die "cannot read the home directory on $(_lv_where)"
    cache="$cache/.cache/kinference-playground/images"
  else
    cache="$(_provider_state_dir)/images"
  fi
  file="$cache/$(basename "$IMAGE_URL")"
  _lv_host mkdir -p "$cache" || die "cannot create $cache on $(_lv_where)"
  if _lv_host test -f "$file" && [ "$(_lv_sha256 "$file")" = "$IMAGE_SHA256" ]; then
    log "guest image already cached and verified: $file"
  else
    log "downloading the guest image to $file on $(_lv_where): $IMAGE_URL"
    _lv_host curl -fsSL --retry 3 -o "$file.part" "$IMAGE_URL" || die "download failed on $(_lv_where): $IMAGE_URL"
    got="$(_lv_sha256 "$file.part")" || exit 1
    if [ "$got" != "$IMAGE_SHA256" ]; then
      _lv_host rm -f "$file.part"
      die "guest image checksum mismatch: downloaded file is $got but pins.env pins $IMAGE_SHA256"
    fi
    _lv_host mv "$file.part" "$file" || die "cannot move $file.part into place on $(_lv_where)"
    log "guest image sha256 verified: $IMAGE_SHA256"
  fi
  LIBVIRT_BASE_IMAGE="$file"
}

_lv_key() { printf '%s/ssh/id_ed25519\n' "$(_provider_state_dir)"; }

# _lv_user_data <file>: write the cloud-init user-data for the VM.
_lv_user_data() {
  local key
  key="$(_lv_key)"
  if [ ! -f "$key" ]; then
    mkdir -p "$(dirname "$key")"
    ssh-keygen -q -t ed25519 -N '' -C "$PLAYGROUND_MARKER" -f "$key" || die "ssh-keygen failed"
  fi
  {
    printf '%s\n' '#cloud-config' "hostname: $VM_NAME" 'users:' "  - name: $LIBVIRT_VM_USER"
    printf '%s\n' '    sudo: "ALL=(ALL) NOPASSWD:ALL"' '    shell: /bin/bash' '    lock_passwd: true'
    printf '%s\n' '    ssh_authorized_keys:' "      - $(cat "$key.pub")"
  } > "$1" || die "cannot write $1"
}

# _lv_volumes <pool> <disk-GiB>: build the seed ISO where libvirt runs and
# create the disk and seed volumes from the base image. Runs in a subshell so
# its cleanup trap never replaces a caller's.
_lv_volumes() (
  local pool="$1" disk="$2" tmp local_ud size
  local_ud="$(_provider_state_dir)/user-data"
  _lv_user_data "$local_ud"
  tmp="$(_lv_host mktemp -d)" || die "mktemp -d failed on $(_lv_where)"
  # Expanded now: the function's locals are gone when the trap runs.
  trap "_lv_host rm -rf $(printf '%q' "$tmp")" EXIT
  trap 'exit 130' INT TERM
  _lv_host tee "$tmp/user-data" >/dev/null < "$local_ud" || die "cannot copy the cloud-init user-data to $(_lv_where)"
  _lv_host cloud-localds "$tmp/seed.iso" "$tmp/user-data" || die "cloud-localds failed on $(_lv_where)"
  size="$(_lv_host stat -c %s "$tmp/seed.iso")" || die "cannot read the seed ISO size on $(_lv_where)"
  _lv_delete_volumes "$pool"
  _virsh vol-create-as "$pool" "$VM_NAME.qcow2" "${disk}G" --format qcow2 >/dev/null || die "cannot create volume $VM_NAME.qcow2"
  _virsh vol-upload --pool "$pool" "$VM_NAME.qcow2" "$LIBVIRT_BASE_IMAGE" || die "cannot upload the guest image to $VM_NAME.qcow2"
  _virsh vol-resize --pool "$pool" "$VM_NAME.qcow2" "${disk}G" >/dev/null || die "cannot resize $VM_NAME.qcow2 to ${disk}GiB"
  _virsh vol-create-as "$pool" "$VM_NAME-seed.iso" "$size" --format raw >/dev/null || die "cannot create volume $VM_NAME-seed.iso"
  _virsh vol-upload --pool "$pool" "$VM_NAME-seed.iso" "$tmp/seed.iso" || die "cannot upload the cloud-init seed"
)

# _lv_create: create and start the VM.
_lv_create() {
  local arch pool disk
  arch="$(_lv_host uname -m)" || die "cannot run uname -m on $(_lv_where)"
  arch="$(_provider_image_arch "$arch")" || exit 1
  _virsh net-info "$LIBVIRT_NET" >/dev/null || die "libvirt network '$LIBVIRT_NET' not found on $(_lv_where)"
  pool="$(_lv_pool)" || exit 1
  disk="$(_provider_gib "$VM_DISK")" || exit 1
  _lv_image "$arch"
  _lv_volumes "$pool" "$disk" || exit 1
  _libvirt_install_args "$pool" "$arch"
  log "creating libvirt VM $VM_NAME on $(_lv_where) ($VM_CPUS CPUs, $VM_MEMORY memory, $VM_DISK disk)"
  _lv_host virt-install "${LIBVIRT_INSTALL_ARGS[@]}" >/dev/null || die "virt-install $VM_NAME failed on $(_lv_where)"
}

# _lv_guest <ip> <command>...: run a command in the VM over ssh (through
# LIBVIRT_HOST when set). stdin passes through.
_lv_guest() {
  local ip="$1" jump=()
  shift
  if [ -n "$LIBVIRT_HOST" ]; then jump=(-J "$LIBVIRT_HOST"); fi
  ssh -i "$(_lv_key)" -o BatchMode=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null \
    -o LogLevel=ERROR -o ConnectTimeout=5 ${jump[@]+"${jump[@]}"} -- "$LIBVIRT_VM_USER@$ip" "$(_lv_q "$@")"
}

# _lv_wait_guest <ip>: wait until ssh works and cloud-init has finished.
_lv_wait_guest() {
  local i
  log "waiting for $VM_NAME ($1) to finish cloud-init"
  for ((i = 0; i < 60; i++)); do
    if _lv_guest "$1" cloud-init status --wait </dev/null >/dev/null 2>&1; then return 0; fi
    sleep 5
  done
  die "$VM_NAME at $1 did not finish cloud-init; check: virsh -c $LIBVIRT_URI console $VM_NAME (on $(_lv_where))"
}
