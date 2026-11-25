load provider_helpers

# Provider dispatch, existing, lima, and the libvirt marker checks.
# The libvirt create path, volumes, cloud-init wait and tunnel are in
# provider_libvirt.bats.

# --- existing ---------------------------------------------------------------

@test "existing: provider_down makes no call at all and says the cluster is left alone" {
  cfg existing
  mkdir -p "$DEMO/.state"; echo sensitive-local > "$DEMO/.state/applied-policy"
  prov provider_down
  assert_status 0
  refute_file "$DEMO/.state/applied-policy"
  assert_output_has "left alone"
  assert_output_has "my-ctx"
  refute_log 'delete'
  assert_eq "" "$(cat "$STUB_CALL_LOG")"
}

@test "existing: provider_context prints KUBE_CONTEXT and no playground kubeconfig" {
  cfg existing
  prov 'echo "ctx=$(provider_context) kc=[$(provider_kubeconfig)]"'
  assert_status 0
  assert_output_has "ctx=my-ctx kc=[]"
}

# --- lima -------------------------------------------------------------------

@test "lima: provider_context and provider_kubeconfig point into .state" {
  cfg lima
  prov 'echo "ctx=$(provider_context) kc=$(provider_kubeconfig)"'
  assert_status 0
  assert_output_has "ctx=kinference-playground kc=$DEMO/.state/kubeconfig"
}

@test "lima: a same-name VM without the marker makes up and down die naming it" {
  cfg lima
  reply limactl "list --format json" "$UNMARKED_LIMA"
  prov provider_up
  assert_status 1
  assert_output_has "$VM"
  assert_output_has "lacks the marker kinference-playground"
  prov provider_down
  assert_status 1
  assert_output_has "$VM"
  assert_output_has "lacks the marker"
  refute_log 'limactl (start|delete|shell|create)'
}

@test "lima: up on a running marked VM reuses it and writes only .state/kubeconfig" {
  cfg lima
  reply limactl "list --format json" "$MARKED_LIMA"
  reply limactl "shell --workdir / $VM sudo cat /etc/rancher/k3s/k3s.yaml" "$K3S_KUBECONFIG"
  prov provider_up
  assert_status 0
  refute_log 'limactl (start|delete|create)'
  assert_log "^limactl shell --workdir / $VM sudo env INSTALL_K3S_VERSION=v1\.37\.2\+k3s1 bash -s$"
  run cat "$DEMO/.state/kubeconfig"
  assert_output_has "server: https://127.0.0.1:16443"
  assert_output_has "current-context: kinference-playground"
  assert_output_lacks "default"
  refute_file "$HOME/.kube"
}

@test "lima: up with no VM renders the template with the pinned image digest and starts it" {
  cfg lima
  reply_nth 1 limactl "list --format json" ""
  reply_nth 2 limactl "list --format json" "$MARKED_LIMA"
  reply limactl "shell --workdir / $VM sudo cat /etc/rancher/k3s/k3s.yaml" "$K3S_KUBECONFIG"
  prov provider_up
  assert_status 0
  assert_log "^limactl start --name=$VM --tty=false $DEMO/.state/lima.yaml$"
  run cat "$DEMO/.state/lima.yaml"
  assert_output_has "digest: \"sha256:$ARM64_SHA\""
  assert_output_has 'arch: "aarch64"'
  assert_output_has 'memory: "8GiB"'
  assert_output_has 'playground: "kinference-playground"'
  assert_output_lacks "@"
}

@test "lima: down deletes a marked VM and its kubeconfig" {
  cfg lima
  reply limactl "list --format json" "$MARKED_LIMA"
  mkdir -p "$DEMO/.state"; echo old > "$DEMO/.state/kubeconfig"
  prov provider_down
  assert_status 0
  assert_log "^limactl delete --force $VM$"
  refute_file "$DEMO/.state/kubeconfig"
}

@test "lima: down with no VM deletes nothing" {
  cfg lima
  reply limactl "list --format json" ""
  prov provider_down
  assert_status 0
  assert_output_has "nothing to delete"
  refute_log 'delete'
}

@test "without a demo directory, state paths fail instead of pointing elsewhere" {
  cfg lima
  local nodemo="$WORK/not-a-demo"
  mkdir -p "$nodemo"
  prov "PROVIDER_DEMO_DIR='$nodemo'; _provider_remove_kubeconfig; echo removed"
  assert_status 1
  assert_output_has "install-k3s.sh not found"
  assert_output_lacks "removed"
  prov "PROVIDER_DEMO_DIR='$nodemo'; provider_kubeconfig"
  assert_status 1
  assert_output_lacks "/kubeconfig"
  # In a condition (set -e off) the volume record lookup still stops.
  prov "PROVIDER_DEMO_DIR='$nodemo'; if _lv_vols_recorded_any; then echo recorded=yes; else echo recorded=no; fi"
  assert_status 1
  assert_output_lacks "recorded="
}

@test "lima: down stops before deleting state files when the demo directory is wrong" {
  cfg lima
  reply limactl "list --format json" ""
  prov "PROVIDER_DEMO_DIR='$WORK/not-a-demo'; provider_down"
  assert_status 1
  assert_output_has "install-k3s.sh not found"
}

# --- libvirt markers and arguments -----------------------------------------

@test "libvirt: a same-name domain without the marker makes up and down die naming it" {
  cfg libvirt
  libvirt_domain "someone-elses-vm"
  prov provider_up
  assert_status 1
  assert_output_has "$VM"
  assert_output_has "lacks the marker kinference-playground"
  prov provider_down
  assert_status 1
  assert_output_has "$VM"
  assert_output_has "lacks the marker"
  refute_log 'virt-install|destroy|undefine|vol-|start'
}

@test "libvirt with LIBVIRT_HOST runs virsh through ssh to that host only" {
  cfg libvirt me@kvm-box
  export STUB_SSH_EXEC=me@kvm-box
  libvirt_domain "$VM"
  prov provider_down
  assert_status 0
  assert_log "^ssh:me@kvm-box virsh -c qemu:///system destroy $VM$"
  assert_log "^ssh:me@kvm-box virsh -c qemu:///system undefine $VM --remove-all-storage --nvram$"
  refute_log '^virsh'
  assert_eq 7 "$(grep -c '^ARGS' "$STUB_SSH_LOG")"
  assert_eq "" "$(grep '^ARGS' "$STUB_SSH_LOG" | grep -v -e '-o BatchMode=yes -- me@kvm-box ' || true)"
}

@test "libvirt with LIBVIRT_HOST: an unmarked domain stops up over ssh too" {
  cfg libvirt me@kvm-box
  export STUB_SSH_EXEC=me@kvm-box
  libvirt_domain ""
  prov provider_up
  assert_status 1
  assert_output_has "a libvirt domain named $VM already exists and lacks the marker"
  assert_log "^ssh:me@kvm-box virsh -c qemu:///system desc --title $VM$"
  refute_log '^virsh|virt-install|destroy|undefine'
}

@test "libvirt: VM_MEMORY in GiB becomes MiB for virt-install, with the marker as title" {
  cfg libvirt
  prov '_libvirt_mib 8GiB; VM_MEMORY=12GiB; _libvirt_install_args default AMD64; printf "%s\n" "${LIBVIRT_INSTALL_ARGS[@]}"'
  assert_status 0
  assert_eq 8192 "${lines[0]}"
  assert_output_has $'--memory\n12288'
  assert_output_has $'--vcpus\n4'
  assert_output_has $'--metadata\ntitle=kinference-playground'
  assert_output_has "vol=default/$VM.qcow2,bus=virtio"
  assert_output_lacks "uefi"
  prov '_libvirt_install_args default ARM64; printf "%s\n" "${LIBVIRT_INSTALL_ARGS[@]}"'
  assert_output_has $'--boot\nuefi'
}
