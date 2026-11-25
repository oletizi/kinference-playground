# Shared setup for the provider tests. They run lib/provider.sh against the
# limactl, virsh, ssh, curl and sha256sum stubs in test/stubs: every call
# lands in STUB_CALL_LOG (ssh arguments in STUB_SSH_LOG, curl URLs in
# STUB_CURL_LOG) and answers come from fixtures (reply, reply_nth in
# helpers.bash). Guest (VM) ssh calls answer as the fixture tool "guest".
load helpers

VM=kinference-playground
IP=192.168.122.50
ARM64_SHA=50e24e1fb79e89116e939d90aa7738f7af48c442fa1bc2510131e0b39c50348e
ARM64_IMG=ubuntu-24.04-server-cloudimg-arm64.img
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
DOMIFADDR=" Name       MAC address          Protocol     Address
-------------------------------------------------------------------------------
 vnet0      52:54:00:aa:bb:cc    ipv4         $IP/24"
WAIT_KEY="timeout 600 cloud-init status --wait --long"

setup() {
  WORK="$(mktemp -d)"
  export STUB_CALL_LOG="$WORK/calls.log" STUB_FIXTURES="$WORK/fixtures" STUB_SSH_LOG="$WORK/ssh.log"
  export STUB_CURL_LOG="$WORK/curl.log" STUB_CURL_BINARY_BODY=fake-image STUB_SHA256=$ARM64_SHA
  : > "$STUB_CALL_LOG"; : > "$STUB_SSH_LOG"; : > "$STUB_CURL_LOG"
  export STUB_UNAME_S=Darwin STUB_UNAME_M=arm64 STUB_SSH_GUEST=1
  # A short directory: the control socket path has a length limit.
  SOCKDIR="$(mktemp -d /tmp/kpgt.XXXXXX)"
  export LIBVIRT_RETRY_DELAY=0 PROVIDER_SOCKET_DIR="$SOCKDIR"
  DEMO="$WORK/demo"; mkdir -p "$DEMO"
  ln -s "$REPO_ROOT/demos/routing-policy/cluster" "$DEMO/cluster"
  cp "$REPO_ROOT/demos/routing-policy/pins.env" "$DEMO/pins.env"
  export PROVIDER_DEMO_DIR="$DEMO" HOME="$WORK/home"
  mkdir -p "$HOME"
  # libvirt tools that only log their calls (with the ssh host when run
  # through the ssh stub); cloud-localds also writes its output file.
  FAKEBIN="$WORK/fakebin"; mkdir -p "$FAKEBIN"
  local t
  for t in virt-install cloud-localds; do
    printf '#!/bin/sh\necho "${STUB_VIA_SSH:+ssh:$STUB_VIA_SSH }%s $*" >> "$STUB_CALL_LOG"\n' "$t" > "$FAKEBIN/$t"
    chmod +x "$FAKEBIN/$t"
  done
  printf ': > "$1"\n' >> "$FAKEBIN/cloud-localds"
}

teardown() { rm -rf "$WORK" "$SOCKDIR"; }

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
  virsh_vols default
  reply virsh "list --all --name" "$VM"
  reply virsh "domstate $VM" "running"
  reply virsh "desc --title $VM" "$1"
}

# libvirt_new_vm: no domain yet; after virt-install the VM gets IP and k3s.
libvirt_new_vm() {
  virsh_vols default
  reply virsh "domifaddr $VM --source lease" "$DOMIFADDR"
  reply guest "sudo cat /etc/rancher/k3s/k3s.yaml" "$K3S_KUBECONFIG"
}

# virsh_vols <pool> <volume>...: vol-list answers as virsh does (a table of
# Name and Path); vol-list --name fails, as it does in virsh 12, which has no
# such option.
virsh_vols() {
  local pool="$1" v body
  shift
  body=$' Name   Path\n------------------------------------------'
  for v in "$@"; do body+=$'\n'" $v   /var/lib/libvirt/images/$v"; done
  reply virsh "vol-list --pool $pool" "$body"$'\n'
  reply virsh "vol-list --pool $pool --name" "error: command 'vol-list' doesn't support option --name"
  reply_rc virsh "vol-list --pool $pool --name" 1
}

# vol_calls: the logged volume calls, one per line, without the ssh prefix.
vol_calls() {
  grep -E 'virsh .*vol-(create-as|upload|resize|delete)' "$STUB_CALL_LOG" |
    awk '{for (i = 1; i <= NF; i++) if ($i ~ /^vol-/) {s = $i; for (j = i + 1; j <= NF; j++) s = s " " $j; print s; break}}'
}
