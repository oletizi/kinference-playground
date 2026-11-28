load provider_helpers

# The libvirt create path, volume ownership, the cloud-init wait and the API
# port-forward, against the virsh, ssh, curl and sha256sum stubs.

REMOTE_CACHE_IMG() { printf '%s/.cache/kinference-playground/images/%s' "$HOME" "$ARM64_IMG"; }

# --- create path ------------------------------------------------------------

@test "libvirt remote create: image, volumes, virt-install over ssh, guest via -J, kubeconfig via the tunnel" {
  cfg libvirt me@kvm-box
  export STUB_SSH_EXEC=me@kvm-box
  libvirt_new_vm
  prov provider_up
  assert_status 0
  # The image is downloaded on the host, checked, then moved into the cache.
  assert_eq "https://cloud-images.ubuntu.com/releases/noble/release-20261017/$ARM64_IMG" "$(cat "$STUB_CURL_LOG")"
  assert_file "$(REMOTE_CACHE_IMG)"
  refute_file "$(REMOTE_CACHE_IMG).part"
  assert_output_has "guest image sha256 verified: $ARM64_SHA"
  # Every libvirt command ran on the host, none here.
  refute_log '^(virsh|virt-install|cloud-localds) '
  assert_log '^ssh:me@kvm-box cloud-localds '
  assert_eq "vol-create-as default $VM.qcow2 40G --format qcow2
vol-upload --pool default $VM.qcow2 $(REMOTE_CACHE_IMG)
vol-resize --pool default $VM.qcow2 40G
vol-create-as default $VM-seed.iso 0 --format raw" "$(vol_calls | head -n 4)"
  assert_log "^ssh:me@kvm-box virsh -c qemu:///system vol-upload --pool default $VM-seed.iso .*/seed\.iso$"
  assert_log "^ssh:me@kvm-box virt-install --connect qemu:///system --name $VM --metadata title=kinference-playground --memory 8192 --vcpus 4 "
  assert_log '^ssh:me@kvm-box virt-install .* --boot uefi$'
  # The VM is reached through the host, and the API through the port-forward.
  assert_log "^guest $WAIT_KEY$"
  assert_log '^guest sudo env INSTALL_K3S_VERSION=v1\.37\.2\+k3s1 bash -s$'
  run grep -c -e "-J me@kvm-box -- kpg@$IP " "$STUB_SSH_LOG"
  assert_eq 3 "$output"
  port="$(cat "$DEMO/.state/api-port")"
  run grep -e '^ARGS: -f -N -M' "$STUB_SSH_LOG"
  assert_output_has "-L 127.0.0.1:$port:$IP:6443 -- me@kvm-box"
  run cat "$DEMO/.state/kubeconfig"
  assert_output_has "server: https://127.0.0.1:$port"
  assert_output_has "current-context: kinference-playground"
  run cat "$DEMO/.state/libvirt-volumes"
  assert_eq $'me@kvm-box\tdefault\t'"$VM.qcow2"$'\nme@kvm-box\tdefault\t'"$VM-seed.iso" "$output"
}

@test "libvirt local create: runs here, guest ssh without a jump, kubeconfig points at the VM" {
  cfg libvirt
  libvirt_new_vm
  prov provider_up
  assert_status 0
  refute_log '^ssh:'
  assert_file "$DEMO/.state/images/$ARM64_IMG"
  assert_log "^virsh -c qemu:///system vol-upload --pool default $VM.qcow2 $DEMO/.state/images/$ARM64_IMG$"
  assert_log "^virt-install --connect qemu:///system --name $VM --metadata title=kinference-playground --memory 8192 "
  run grep -c -e "-- kpg@$IP " "$STUB_SSH_LOG"
  assert_eq 3 "$output"
  run grep -e ' -J ' -e '^ARGS: -f' "$STUB_SSH_LOG"
  assert_eq "" "$output"
  run cat "$DEMO/.state/kubeconfig"
  assert_output_has "server: https://$IP:6443"
}

@test "libvirt create: a cached image with the pinned sha256 is not downloaded again" {
  cfg libvirt
  libvirt_new_vm
  mkdir -p "$DEMO/.state/images"; echo cached > "$DEMO/.state/images/$ARM64_IMG"
  prov provider_up
  assert_status 0
  assert_output_has "already cached and verified"
  assert_eq "" "$(cat "$STUB_CURL_LOG")"
}

@test "libvirt create: a checksum mismatch dies, removes the .part file and creates nothing" {
  cfg libvirt me@kvm-box
  export STUB_SSH_EXEC=me@kvm-box STUB_SHA256=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
  libvirt_new_vm
  prov provider_up
  assert_status 1
  assert_output_has "checksum mismatch"
  assert_output_has "$ARM64_SHA"
  refute_file "$(REMOTE_CACHE_IMG).part"
  refute_file "$(REMOTE_CACHE_IMG)"
  refute_log 'vol-create-as|virt-install'
}

# --- volume ownership -------------------------------------------------------

@test "libvirt create: same-name volumes the playground did not create stop up, nothing deleted" {
  cfg libvirt
  libvirt_new_vm
  virsh_vols default "$VM.qcow2"
  prov provider_up
  assert_status 1
  assert_output_has "$VM.qcow2"
  assert_output_has "did not create"
  assert_output_has "vol-delete --pool default"
  refute_log 'vol-delete|vol-create-as|virt-install'
}

@test "libvirt create: volumes recorded by this checkout are replaced" {
  cfg libvirt
  libvirt_new_vm
  virsh_vols default "$VM.qcow2" "$VM-seed.iso"
  mkdir -p "$DEMO/.state"
  printf 'local\tdefault\t%s\nlocal\tdefault\t%s\n' "$VM.qcow2" "$VM-seed.iso" > "$DEMO/.state/libvirt-volumes"
  prov provider_up
  assert_status 0
  assert_log "^virsh -c qemu:///system vol-delete --pool default $VM.qcow2$"
  assert_log "^virsh -c qemu:///system vol-delete --pool default $VM-seed.iso$"
  assert_log "vol-create-as default $VM.qcow2 40G"
}

@test "libvirt create: a volume list with only other volumes creates both volumes" {
  cfg libvirt
  libvirt_new_vm
  virsh_vols default "other-vm.qcow2" "$VM.qcow2.bak"
  prov provider_up
  assert_status 0
  assert_log "vol-create-as default $VM.qcow2 40G"
  refute_log 'vol-delete'
}

@test "libvirt create: a volume list without the table rule stops up, nothing created" {
  cfg libvirt
  libvirt_new_vm
  reply virsh "vol-list --pool default" " $VM.qcow2   /var/lib/libvirt/images/$VM.qcow2"
  prov provider_up
  assert_status 1 || return 1
  assert_output_has "no table rule" || return 1
  refute_log 'vol-delete|vol-create-as|virt-install'
}

# A volume is recorded only once this checkout's vol-create-as has made it:
# a same-named volume that appears first makes the create fail, and must not
# end up in the record, where a later cluster-up or cluster-down would delete it.
@test "libvirt create: a failed disk create records no volume" {
  cfg libvirt
  libvirt_new_vm
  reply_rc virsh "vol-create-as default $VM.qcow2 40G --format qcow2" 1
  prov provider_up
  assert_status 1 || return 1
  assert_output_has "cannot create volume $VM.qcow2" || return 1
  if [ -f "$DEMO/.state/libvirt-volumes" ]; then
    run cat "$DEMO/.state/libvirt-volumes"
    assert_eq "" "$output" || return 1
  fi
  refute_log 'virt-install'
}

@test "libvirt create: a failed seed create records only the disk it made" {
  cfg libvirt
  libvirt_new_vm
  reply_rc virsh "vol-create-as default $VM-seed.iso 0 --format raw" 1
  prov provider_up
  assert_status 1 || return 1
  assert_output_has "cannot create volume $VM-seed.iso" || return 1
  run cat "$DEMO/.state/libvirt-volumes"
  assert_eq $'local\tdefault\t'"$VM.qcow2" "$output"
}

@test "libvirt down with a marked domain leaves same-name volumes this checkout did not record" {
  cfg libvirt
  libvirt_domain "$VM"
  virsh_vols default "$VM.qcow2" "$VM-seed.iso"
  prov provider_down
  assert_status 0 || return 1
  assert_log "undefine $VM --remove-all-storage --nvram$" || return 1
  refute_log 'vol-delete'
}

@test "libvirt down with a marked domain deletes a leftover volume this checkout recorded" {
  cfg libvirt
  libvirt_domain "$VM"
  virsh_vols default "$VM.qcow2" "$VM-seed.iso"
  mkdir -p "$DEMO/.state"
  printf 'local\tdefault\t%s\n' "$VM-seed.iso" > "$DEMO/.state/libvirt-volumes"
  prov provider_down
  assert_status 0 || return 1
  assert_log "vol-delete --pool default $VM-seed.iso$" || return 1
  refute_log "vol-delete --pool default $VM.qcow2" || return 1
  refute_file "$DEMO/.state/libvirt-volumes"
}

@test "libvirt down with no domain deletes only the volumes this checkout recorded" {
  cfg libvirt
  virsh_vols default "$VM.qcow2" "$VM-seed.iso"
  mkdir -p "$DEMO/.state"
  printf 'local\tdefault\t%s\n' "$VM.qcow2" > "$DEMO/.state/libvirt-volumes"
  prov provider_down
  assert_status 0
  assert_log "vol-delete --pool default $VM.qcow2$"
  refute_log "vol-delete --pool default $VM-seed.iso"
  refute_file "$DEMO/.state/libvirt-volumes"
}

# --- cloud-init wait --------------------------------------------------------

@test "cloud-init wait: exit 0 is done" {
  cfg libvirt
  prov "_lv_wait_guest $IP"
  assert_status 0
  assert_log "^guest $WAIT_KEY$"
}

@test "cloud-init wait: exit 2 is done with warnings, which are shown" {
  cfg libvirt
  reply guest "$WAIT_KEY" "status: done"$'\n'"recoverable_errors: WARNING x"
  reply_rc guest "$WAIT_KEY" 2
  prov "_lv_wait_guest $IP"
  assert_status 0
  assert_output_has "finished with warnings"
  assert_output_has "recoverable_errors: WARNING x"
}

@test "cloud-init wait: exit 1 dies with the status output, without retrying" {
  cfg libvirt
  reply guest "$WAIT_KEY" "status: error"
  reply_rc guest "$WAIT_KEY" 1
  prov "_lv_wait_guest $IP"
  assert_status 1
  assert_output_has "failed (exit 1)"
  assert_output_has "status: error"
  assert_eq 1 "$(grep -c '^guest' "$STUB_CALL_LOG")"
}

@test "cloud-init wait: exit 124 dies naming the 600 second limit" {
  cfg libvirt
  reply_rc guest "$WAIT_KEY" 124
  prov "_lv_wait_guest $IP"
  assert_status 1
  assert_output_has "timed out after 600 seconds waiting for cloud-init"
}

@test "cloud-init wait: ssh failures (255) are retried, then it succeeds" {
  cfg libvirt
  reply_nth_rc 1 guest "$WAIT_KEY" 255
  reply_nth_rc 2 guest "$WAIT_KEY" 255
  prov "_lv_wait_guest $IP"
  assert_status 0
  assert_eq 3 "$(grep -c '^guest' "$STUB_CALL_LOG")"
}

@test "cloud-init wait: ssh failing every time stops after LIBVIRT_RETRIES tries" {
  cfg libvirt
  reply_rc guest "$WAIT_KEY" 255
  export LIBVIRT_RETRIES=3
  prov "_lv_wait_guest $IP"
  assert_status 1
  assert_output_has "timed out waiting for ssh to $VM ($IP) after 3 tries"
  assert_eq 3 "$(grep -c '^guest' "$STUB_CALL_LOG")"
}

# --- API port-forward -------------------------------------------------------

@test "tunnel: forward through LIBVIRT_HOST, short control socket recorded in .state, port reused" {
  cfg libvirt me@kvm-box
  export STUB_SSH_EXEC=me@kvm-box
  prov "_lv_tunnel_start $IP; echo \"port=\$LIBVIRT_API_PORT\""
  assert_status 0
  port="$(cat "$DEMO/.state/api-port")"
  sock="$(cat "$DEMO/.state/api-tunnel.path")"
  assert_output_has "port=$port"
  assert_eq "$PROVIDER_SOCKET_DIR/kpg-${ARM64_SHA:0:12}.sock" "$sock"
  run cat "$STUB_SSH_LOG"
  assert_output_has "ARGS: -f -N -M -S $sock -o BatchMode=yes -o ExitOnForwardFailure=yes -L 127.0.0.1:$port:$IP:6443 -- me@kvm-box"
  echo 17999 > "$DEMO/.state/api-port"
  prov "_lv_tunnel_start 192.168.122.51"
  assert_status 0
  run cat "$STUB_SSH_LOG"
  assert_output_has "-L 127.0.0.1:17999:192.168.122.51:6443 -- me@kvm-box"
}

@test "tunnel: the default control socket directory is /tmp, not TMPDIR" {
  cfg libvirt me@kvm-box
  unset PROVIDER_SOCKET_DIR
  prov '_lv_socket_path'
  assert_status 0
  assert_eq "/tmp/kpg-${ARM64_SHA:0:12}.sock" "$output"
}

@test "tunnel: a control socket path that is too long dies with a clear message" {
  cfg libvirt me@kvm-box
  export STUB_SSH_EXEC=me@kvm-box
  export PROVIDER_SOCKET_DIR="$WORK/$(printf 'd%.0s' $(seq 1 90))"
  prov "_lv_tunnel_start $IP"
  assert_status 1
  assert_output_has "at most 86"
  assert_output_has "PROVIDER_SOCKET_DIR"
  run grep -c '^ARGS: -f' "$STUB_SSH_LOG"
  assert_eq 0 "$output"
}

@test "tunnel: a stale non-socket file at the control path is removed" {
  cfg libvirt me@kvm-box
  export STUB_SSH_EXEC=me@kvm-box
  stale="$PROVIDER_SOCKET_DIR/kpg-${ARM64_SHA:0:12}.sock"
  echo junk > "$stale"
  prov "_lv_tunnel_start $IP"
  assert_status 0
  assert_output_has "stale file"
  refute_file "$stale"
}

@test "tunnel: a saved port that is in use dies naming the port and the .state file" {
  cfg libvirt me@kvm-box
  export STUB_SSH_EXEC=me@kvm-box
  mkdir -p "$DEMO/.state"; echo 17999 > "$DEMO/.state/api-port"
  prov "_provider_port_in_use() { [ \"\$1\" = 17999 ]; }; _lv_tunnel_start $IP"
  assert_status 1
  assert_output_has "local port 17999"
  assert_output_has "$DEMO/.state/api-port"
  run grep -c '^ARGS: -f' "$STUB_SSH_LOG"
  assert_eq 0 "$output"
}
