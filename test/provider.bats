load helpers

# The provider tests run lib/provider.sh against the limactl, virsh and ssh
# stubs in test/stubs: every call lands in STUB_CALL_LOG (ssh in STUB_SSH_LOG)
# and answers come from fixtures (reply, reply_nth in helpers.bash).

VM=kinference-playground
MARKED_LIMA='{"name":"kinference-playground","status":"Running","param":{"playground":"kinference-playground"},"config":{"portForwards":[{"guestPort":6443,"hostIP":"127.0.0.1","hostPort":16443},{"guestPortRange":[1,65535],"ignore":true}]}}'
UNMARKED_LIMA='{"name":"kinference-playground","status":"Running","param":{},"config":{}}'
K3S_KUBECONFIG='apiVersion: v1
clusters:
- cluster:
    certificate-authority-data: AAAA
    server: https://127.0.0.1:6443
  name: default
contexts:
- context:
    cluster: default
    user: default
  name: default
current-context: default
kind: Config
users:
- name: default
  user:
    client-key-data: CCCC'

setup() {
  WORK="$(mktemp -d)"
  export STUB_CALL_LOG="$WORK/calls.log" STUB_FIXTURES="$WORK/fixtures" STUB_SSH_LOG="$WORK/ssh.log"
  : > "$STUB_CALL_LOG"; : > "$STUB_SSH_LOG"
  export STUB_UNAME_S=Darwin STUB_UNAME_M=arm64
  DEMO="$WORK/demo"; mkdir -p "$DEMO"
  ln -s "$REPO_ROOT/demos/routing-policy/cluster" "$DEMO/cluster"
  cp "$REPO_ROOT/demos/routing-policy/pins.env" "$DEMO/pins.env"
  export PROVIDER_DEMO_DIR="$DEMO" HOME="$WORK/home"
  mkdir -p "$HOME"
  # Do-nothing libvirt tools that only log their calls.
  FAKEBIN="$WORK/fakebin"; mkdir -p "$FAKEBIN"
  local t
  for t in virt-install cloud-localds; do
    printf '#!/bin/sh\necho "%s $*" >> "$STUB_CALL_LOG"\n' "$t" > "$FAKEBIN/$t"
    chmod +x "$FAKEBIN/$t"
  done
}

teardown() { rm -rf "$WORK"; }

# cfg <provider> [libvirt-host]: write the demo's config.local.env.
cfg() {
  printf '%s\n' "PROVIDER=$1" KUBE_CONTEXT=my-ctx "VM_NAME=$VM" VM_CPUS=4 VM_MEMORY=8GiB \
    VM_DISK=40GiB "LIBVIRT_HOST=${2:-}" GATEWAY_LOCAL_PORT=8080 NAMESPACE=kpg > "$DEMO/config.local.env"
}

# prov <shell>: run with the stubs first on PATH, the config loaded.
prov() {
  run env PATH="$FAKEBIN:$REPO_ROOT/test/stubs:/usr/bin:/bin" bash -c \
    "source '$REPO_ROOT/lib/common.sh'; source '$REPO_ROOT/lib/config.sh'
     source '$REPO_ROOT/lib/prereqs.sh'; source '$REPO_ROOT/lib/provider.sh'
     config_load '$DEMO'; $1"
}

# libvirt_domain <title>: virsh reports a running domain VM with that title.
libvirt_domain() {
  reply virsh "list --all --name" "$VM"
  reply virsh "domstate $VM" "running"
  reply virsh "desc --title $VM" "$1"
}

# --- existing ---------------------------------------------------------------

@test "existing: provider_down makes no call at all and says the cluster is left alone" {
  cfg existing
  prov provider_down
  [ "$status" -eq 0 ]
  assert_output_has "left alone"
  assert_output_has "my-ctx"
  refute_log 'delete'
  [ ! -s "$STUB_CALL_LOG" ]
}

@test "existing: provider_context prints KUBE_CONTEXT and no playground kubeconfig" {
  cfg existing
  prov 'echo "ctx=$(provider_context) kc=[$(provider_kubeconfig)]"'
  [ "$status" -eq 0 ]
  assert_output_has "ctx=my-ctx kc=[]"
}

# --- lima -------------------------------------------------------------------

@test "lima: provider_context and provider_kubeconfig point into .state" {
  cfg lima
  prov 'echo "ctx=$(provider_context) kc=$(provider_kubeconfig)"'
  [ "$status" -eq 0 ]
  assert_output_has "ctx=kinference-playground kc=$DEMO/.state/kubeconfig"
}

@test "lima: a same-name VM without the marker makes up and down die naming it" {
  cfg lima
  reply limactl "list --format json" "$UNMARKED_LIMA"
  prov provider_up
  [ "$status" -eq 1 ]
  assert_output_has "$VM"
  assert_output_has "lacks the marker kinference-playground"
  prov provider_down
  [ "$status" -eq 1 ]
  assert_output_has "$VM"
  assert_output_has "lacks the marker"
  refute_log 'limactl (start|delete|shell|create)'
}

@test "lima: up on a running marked VM reuses it and writes only .state/kubeconfig" {
  cfg lima
  reply limactl "list --format json" "$MARKED_LIMA"
  reply limactl "shell --workdir / $VM sudo cat /etc/rancher/k3s/k3s.yaml" "$K3S_KUBECONFIG"
  prov provider_up
  [ "$status" -eq 0 ]
  refute_log 'limactl (start|delete|create)'
  assert_log "^limactl shell --workdir / $VM sudo env INSTALL_K3S_VERSION=v1\.37\.2\+k3s1 bash -s$"
  run cat "$DEMO/.state/kubeconfig"
  assert_output_has "server: https://127.0.0.1:16443"
  assert_output_has "current-context: kinference-playground"
  assert_output_lacks "default"
  [ ! -e "$HOME/.kube" ]
}

@test "lima: up with no VM renders the template with the pinned image digest and starts it" {
  cfg lima
  reply_nth 1 limactl "list --format json" ""
  reply_nth 2 limactl "list --format json" "$MARKED_LIMA"
  reply limactl "shell --workdir / $VM sudo cat /etc/rancher/k3s/k3s.yaml" "$K3S_KUBECONFIG"
  prov provider_up
  [ "$status" -eq 0 ]
  assert_log "^limactl start --name=$VM --tty=false $DEMO/.state/lima.yaml$"
  run cat "$DEMO/.state/lima.yaml"
  assert_output_has 'digest: "sha256:50e24e1fb79e89116e939d90aa7738f7af48c442fa1bc2510131e0b39c50348e"'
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
  [ "$status" -eq 0 ]
  assert_log "^limactl delete --force $VM$"
  [ ! -e "$DEMO/.state/kubeconfig" ]
}

@test "lima: down with no VM deletes nothing" {
  cfg lima
  reply limactl "list --format json" ""
  prov provider_down
  [ "$status" -eq 0 ]
  assert_output_has "nothing to delete"
  refute_log 'delete'
}

# --- libvirt ----------------------------------------------------------------

@test "libvirt: a same-name domain without the marker makes up and down die naming it" {
  cfg libvirt
  libvirt_domain "someone-elses-vm"
  prov provider_up
  [ "$status" -eq 1 ]
  assert_output_has "$VM"
  assert_output_has "lacks the marker kinference-playground"
  prov provider_down
  [ "$status" -eq 1 ]
  assert_output_has "$VM"
  assert_output_has "lacks the marker"
  refute_log 'virt-install|destroy|undefine|vol-|start'
}

@test "libvirt with LIBVIRT_HOST runs virsh through ssh to that host only" {
  cfg libvirt me@kvm-box
  export STUB_SSH_EXEC=me@kvm-box
  libvirt_domain "$VM"
  prov provider_down
  [ "$status" -eq 0 ]
  assert_log "^ssh:me@kvm-box virsh -c qemu:///system destroy $VM$"
  assert_log "^ssh:me@kvm-box virsh -c qemu:///system undefine $VM --remove-all-storage --nvram$"
  refute_log '^virsh'
  [ "$(grep -c '^ARGS' "$STUB_SSH_LOG")" -ge 4 ]
  [ -z "$(grep '^ARGS' "$STUB_SSH_LOG" | grep -v -e '-o BatchMode=yes -- me@kvm-box ' || true)" ]
}

@test "libvirt with LIBVIRT_HOST: an unmarked domain stops up over ssh too" {
  cfg libvirt me@kvm-box
  export STUB_SSH_EXEC=me@kvm-box
  libvirt_domain ""
  prov provider_up
  [ "$status" -eq 1 ]
  assert_output_has "a libvirt domain named $VM already exists and lacks the marker"
  assert_log "^ssh:me@kvm-box virsh -c qemu:///system desc --title $VM$"
  refute_log '^virsh|virt-install|destroy|undefine'
}

@test "libvirt: VM_MEMORY in GiB becomes MiB for virt-install, with the marker as title" {
  cfg libvirt
  prov '_libvirt_mib 8GiB; VM_MEMORY=12GiB; _libvirt_install_args default AMD64; printf "%s\n" "${LIBVIRT_INSTALL_ARGS[@]}"'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = 8192 ]
  assert_output_has $'--memory\n12288'
  assert_output_has $'--vcpus\n4'
  assert_output_has $'--metadata\ntitle=kinference-playground'
  assert_output_has "vol=default/$VM.qcow2,bus=virtio"
  assert_output_lacks "uefi"
  prov '_libvirt_install_args default ARM64; printf "%s\n" "${LIBVIRT_INSTALL_ARGS[@]}"'
  assert_output_has $'--boot\nuefi'
}

@test "libvirt remote: the API port-forward goes through LIBVIRT_HOST and its port is recorded" {
  cfg libvirt me@kvm-box
  export STUB_SSH_EXEC=me@kvm-box
  prov '_lv_tunnel_start 192.168.122.50; echo "port=$LIBVIRT_API_PORT"'
  [ "$status" -eq 0 ]
  port="$(cat "$DEMO/.state/api-port")"
  assert_output_has "port=$port"
  run cat "$STUB_SSH_LOG"
  assert_output_has "ARGS: -f -N -M -S $DEMO/.state/api-tunnel.sock -o BatchMode=yes -o ExitOnForwardFailure=yes -L 127.0.0.1:$port:192.168.122.50:6443 -- me@kvm-box"
  echo 17999 > "$DEMO/.state/api-port"
  prov '_lv_tunnel_start 192.168.122.51'
  [ "$status" -eq 0 ]
  run cat "$STUB_SSH_LOG"
  assert_output_has "-L 127.0.0.1:17999:192.168.122.51:6443 -- me@kvm-box"
}
