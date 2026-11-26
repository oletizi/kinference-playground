#!/usr/bin/env bash
# libvirt provider: guest image, cloud-init seed, volumes and ssh to the VM.
# Sourced by lib/provider-libvirt.sh; do not execute.
#
# Image: the pinned Ubuntu image for the libvirt host's architecture
# (uname -m there), downloaded once and checked against its pinned sha256.
# It is cached in .state/images here, or in ~/.cache/kinference-playground/images
# on LIBVIRT_HOST.
# Volumes: <VM_NAME>.qcow2 and <VM_NAME>-seed.iso in the storage pool. Before
# creating them, the playground records them in .state/libvirt-volumes; it
# replaces or deletes a volume of those names only if it is recorded there (or
# belongs to the playground's marked domain), and otherwise stops.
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

_lv_vol_names() { printf '%s\n' "$VM_NAME.qcow2" "$VM_NAME-seed.iso"; }

# _lv_vol_entry <pool> <volume>: the record line for a volume.
_lv_vol_entry() { printf '%s\t%s\t%s\n' "${LIBVIRT_HOST:-local}" "$1" "$2"; }

# _lv_vol_record_file: print the volume record's path. The callers below run
# in conditions, where set -e is off, so each checks it with || exit 1.
_lv_vol_record_file() {
  local state
  state="$(_provider_state_dir)" || exit 1
  printf '%s/libvirt-volumes\n' "$state"
}

# _lv_vol_recorded <pool> <volume>: true if this checkout created the volume.
_lv_vol_recorded() {
  local f
  f="$(_lv_vol_record_file)" || exit 1
  [ -f "$f" ] && grep -Fxq -- "$(_lv_vol_entry "$1" "$2")" "$f"
}

_lv_vols_recorded_any() {
  local f
  f="$(_lv_vol_record_file)" || exit 1
  [ -s "$f" ]
}

# _lv_vol_record <pool> <volume>: record a volume right after this checkout's
# vol-create-as made it. Never before: a same-named volume that appears first
# makes the create fail, and must not be recorded as the playground's.
_lv_vol_record() {
  local f
  f="$(_lv_vol_record_file)" || exit 1
  mkdir -p "${f%/*}" || die "cannot create ${f%/*}"
  _lv_vol_recorded "$1" "$2" || _lv_vol_entry "$1" "$2" >> "$f" || die "cannot write $f"
}

# _lv_vol_list <pool>: print the names of the pool's volumes, one per line.
# virsh vol-list has no --name option (virsh 12 rejects it), so this reads its
# table: the first column of every row after the dashed rule. The VM's volume
# names hold no spaces (VM_NAME is a hostname label). Another volume whose name
# has spaces is cut to its first word; if that word is one of the VM's names,
# cluster-up refuses it as foreign and cluster-down fails on vol-delete: both
# stop rather than touch the wrong volume.
_lv_vol_list() {
  local out
  out="$(_virsh vol-list --pool "$1")" || die "virsh vol-list --pool $1 failed on $(_lv_where)"
  grep -q '^-\{3,\}$' <<<"$out" || die "cannot read virsh vol-list --pool $1 on $(_lv_where): no table rule in its output"
  awk 'rule && NF { print $1 } /^-+$/ { rule = 1 }' <<<"$out"
}

# _lv_delete_volumes <pool> [recorded-only]: delete the VM's disk and seed
# volumes that exist (with recorded-only, only those this checkout recorded).
_lv_delete_volumes() {
  local pool="$1" only="${2:-}" vols v
  vols="$(_lv_vol_list "$pool")" || exit 1
  for v in $(_lv_vol_names); do
    grep -Fxq -- "$v" <<<"$vols" || continue
    if [ "$only" = recorded-only ] && ! _lv_vol_recorded "$pool" "$v"; then continue; fi
    _virsh vol-delete --pool "$pool" "$v" >/dev/null || die "virsh vol-delete $v failed on $(_lv_where)"
  done
}

# _lv_check_volumes <pool>: die naming every existing volume of the VM's
# names that this checkout did not create.
_lv_check_volumes() {
  local pool="$1" vols v foreign=()
  vols="$(_lv_vol_list "$pool")" || exit 1
  for v in $(_lv_vol_names); do
    if grep -Fxq -- "$v" <<<"$vols" && ! _lv_vol_recorded "$pool" "$v"; then foreign+=("$v"); fi
  done
  [ "${#foreign[@]}" -eq 0 ] && return 0
  die "storage pool $pool on $(_lv_where) already has volume(s) ${foreign[*]}, which the playground did not create, and no domain named $VM_NAME exists. The playground will not delete them. Set another VM_NAME in config.local.env, or check they are unused and remove them yourself: virsh -c $LIBVIRT_URI vol-delete --pool $pool <volume>"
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
    cache="$(_provider_state_dir)" || exit 1
    cache="$cache/images"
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

_lv_key() {
  local state
  state="$(_provider_state_dir)" || exit 1
  printf '%s/ssh/id_ed25519\n' "$state"
}

# _lv_user_data <file>: write the cloud-init user-data for the VM.
_lv_user_data() {
  local key pub
  key="$(_lv_key)" || exit 1
  if [ ! -f "$key" ]; then
    mkdir -p "${key%/*}" || die "cannot create ${key%/*}"
    ssh-keygen -q -t ed25519 -N '' -C "$PLAYGROUND_MARKER" -f "$key" || die "ssh-keygen failed"
  fi
  pub="$(cat "$key.pub")" || die "cannot read $key.pub"
  {
    printf '%s\n' '#cloud-config' "hostname: $VM_NAME" 'users:' "  - name: $LIBVIRT_VM_USER"
    printf '%s\n' '    sudo: "ALL=(ALL) NOPASSWD:ALL"' '    shell: /bin/bash' '    lock_passwd: true'
    printf '%s\n' '    ssh_authorized_keys:' "      - $pub"
  } > "$1" || die "cannot write $1"
}

# _lv_volumes <pool> <disk-GiB>: build the seed ISO where libvirt runs and
# create the disk and seed volumes from the base image. Runs in a subshell so
# its cleanup trap never replaces a caller's.
_lv_volumes() (
  local pool="$1" disk="$2" tmp local_ud size
  local_ud="$(_provider_state_dir)" || exit 1
  local_ud="$local_ud/user-data"
  _lv_user_data "$local_ud"
  tmp="$(_lv_host mktemp -d)" || die "mktemp -d failed on $(_lv_where)"
  # Expanded now: the function's locals are gone when the trap runs.
  trap "_lv_host rm -rf $(printf '%q' "$tmp")" EXIT
  trap 'exit 130' INT TERM
  _lv_host tee "$tmp/user-data" >/dev/null < "$local_ud" || die "cannot copy the cloud-init user-data to $(_lv_where)"
  _lv_host cloud-localds "$tmp/seed.iso" "$tmp/user-data" || die "cloud-localds failed on $(_lv_where)"
  size="$(_lv_host sh -c 'wc -c < "$1"' sh "$tmp/seed.iso")" || die "cannot read the seed ISO size on $(_lv_where)"
  size="${size//[!0-9]/}"
  _lv_delete_volumes "$pool" recorded-only
  _virsh vol-create-as "$pool" "$VM_NAME.qcow2" "${disk}G" --format qcow2 >/dev/null || die "cannot create volume $VM_NAME.qcow2"
  _lv_vol_record "$pool" "$VM_NAME.qcow2"
  _virsh vol-upload --pool "$pool" "$VM_NAME.qcow2" "$LIBVIRT_BASE_IMAGE" || die "cannot upload the guest image to $VM_NAME.qcow2"
  _virsh vol-resize --pool "$pool" "$VM_NAME.qcow2" "${disk}G" >/dev/null || die "cannot resize $VM_NAME.qcow2 to ${disk}GiB"
  _virsh vol-create-as "$pool" "$VM_NAME-seed.iso" "$size" --format raw >/dev/null || die "cannot create volume $VM_NAME-seed.iso"
  _lv_vol_record "$pool" "$VM_NAME-seed.iso"
  _virsh vol-upload --pool "$pool" "$VM_NAME-seed.iso" "$tmp/seed.iso" || die "cannot upload the cloud-init seed"
)

# _lv_create: create and start the VM.
_lv_create() {
  local arch pool disk
  arch="$(_lv_host uname -m)" || die "cannot run uname -m on $(_lv_where)"
  arch="$(_provider_image_arch "$arch")" || exit 1
  _virsh net-info "$LIBVIRT_NET" >/dev/null || die "libvirt network '$LIBVIRT_NET' not found on $(_lv_where)"
  pool="$(_lv_pool)" || exit 1
  _lv_check_volumes "$pool"
  disk="$(_provider_gib "$VM_DISK")" || exit 1
  _lv_image "$arch"
  _lv_volumes "$pool" "$disk" || exit 1
  _libvirt_install_args "$pool" "$arch"
  log "creating libvirt VM $VM_NAME on $(_lv_where) ($VM_CPUS CPUs, $VM_MEMORY memory, $VM_DISK disk)"
  _lv_host virt-install "${LIBVIRT_INSTALL_ARGS[@]}" >/dev/null || die "virt-install $VM_NAME failed on $(_lv_where)"
}

# _lv_guest <ip> <command>...: run a command in the VM over ssh (through
# LIBVIRT_HOST when set). stdin passes through. Host keys are not checked or
# kept: the VM is disposable, new on every create, and on a private libvirt
# network.
_lv_guest() {
  local ip="$1" jump=() key
  shift
  if [ -n "$LIBVIRT_HOST" ]; then jump=(-J "$LIBVIRT_HOST"); fi
  key="$(_lv_key)" || exit 1
  ssh -i "$key" -o BatchMode=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null \
    -o LogLevel=ERROR -o ConnectTimeout=5 ${jump[@]+"${jump[@]}"} -- "$LIBVIRT_VM_USER@$ip" "$(_lv_q "$@")"
}

# _lv_wait_guest <ip>: wait until cloud-init has finished in the VM. Retries
# only while ssh cannot connect (exit 255); cloud-init's own wait is capped
# at 600 seconds in the guest. Exit 2 is cloud-init's "done, with warnings".
_lv_wait_guest() {
  local i rc out=""
  log "waiting for $VM_NAME ($1) to finish cloud-init"
  for ((i = 0; i < LIBVIRT_RETRIES; i++)); do
    rc=0
    out="$(_lv_guest "$1" timeout 600 cloud-init status --wait --long </dev/null 2>&1)" || rc=$?
    case "$rc" in
      0) return 0 ;;
      2) log "cloud-init in $VM_NAME finished with warnings:"; printf '%s\n' "$out" >&2; return 0 ;;
      255) sleep "$LIBVIRT_RETRY_DELAY" ;;
      124) die "timed out after 600 seconds waiting for cloud-init in $VM_NAME ($1): $out" ;;
      *) die "cloud-init in $VM_NAME ($1) failed (exit $rc): $out" ;;
    esac
  done
  die "timed out waiting for ssh to $VM_NAME ($1) after $LIBVIRT_RETRIES tries: $out"
}
