#!/usr/bin/env bash
# PROVIDER=lima: a k3s VM on this machine, managed with Lima. Sourced by
# lib/provider.sh (source that file, not this one); do not execute.
#
# The VM comes from cluster/lima.yaml.tmpl, filled in and written to
# .state/lima.yaml: the pinned Ubuntu image for this machine's architecture
# (Lima checks its sha256 digest), VM_CPUS, VM_MEMORY, VM_DISK, and a host
# port for the Kubernetes API server (the first free one from 16443 on,
# kept in the instance's config). k3s is installed by cluster/install-k3s.sh,
# run inside the VM. The kubeconfig points at https://127.0.0.1:<that port>.

# _lima_instance: print "<status>\t<marker>" for VM_NAME, or nothing if no
# such instance exists.
_lima_instance() {
  local json
  json="$(limactl list --format json)" || die "limactl list failed"
  jq -r --arg n "$VM_NAME" 'select(.name == $n) | [.status, (.param.playground // "")] | @tsv' <<<"$json" ||
    die "cannot read the output of limactl list --format json"
}

# _lima_api_port: print the host port forwarded to the guest's 6443.
_lima_api_port() {
  local json port
  json="$(limactl list --format json)" || die "limactl list failed"
  port="$(jq -r --arg n "$VM_NAME" 'select(.name == $n) | .config.portForwards[]?
    | select(.guestPort == 6443 and (.ignore | not)) | .hostPort' <<<"$json" | head -n 1)"
  [[ "$port" =~ ^[0-9]+$ ]] || die "Lima VM $VM_NAME has no port forward for the Kubernetes API (guest port 6443)"
  printf '%s\n' "$port"
}

# _lima_render <file>: write the filled-in template to <file>.
_lima_render() {
  local out="$1" demo arch port
  demo="$(_provider_demo_dir)" || exit 1
  arch="$(_provider_image_arch "$(uname -m)")" || exit 1
  _provider_image "$arch"
  port="$(_provider_free_port)" || exit 1
  case "$arch" in AMD64) arch=x86_64 ;; ARM64) arch=aarch64 ;; esac
  sed -e "s|@IMAGE_URL@|$IMAGE_URL|" -e "s|@IMAGE_SHA256@|$IMAGE_SHA256|" -e "s|@ARCH@|$arch|" \
    -e "s|@CPUS@|$VM_CPUS|" -e "s|@MEMORY@|$VM_MEMORY|" -e "s|@DISK@|$VM_DISK|" \
    -e "s|@MARKER@|$PLAYGROUND_MARKER|" -e "s|@API_PORT@|$port|" \
    "$demo/cluster/lima.yaml.tmpl" > "$out" || die "cannot write $out"
  if grep -q '@[A-Z_]*@' "$out"; then die "$out still has unfilled @...@ values"; fi
}

_lima_shell() { limactl shell --workdir / "$VM_NAME" "$@"; }

lima_up() {
  local info status marker state demo port
  need limactl jq
  _provider_pins
  demo="$(_provider_demo_dir)" || exit 1
  state="$(_provider_state_dir)" || exit 1
  info="$(_lima_instance)" || exit 1
  if [ -z "$info" ]; then
    mkdir -p "$state"
    _lima_render "$state/lima.yaml"
    log "creating Lima VM $VM_NAME ($VM_CPUS CPUs, $VM_MEMORY memory, $VM_DISK disk); the first run downloads the Ubuntu image"
    limactl start --name="$VM_NAME" --tty=false "$state/lima.yaml" ||
      die "limactl start failed for $VM_NAME; see the messages above, then run cluster-down and cluster-up again"
  else
    IFS=$'\t' read -r status marker <<<"$info"
    _provider_require_marker "Lima VM" "$marker"
    case "$status" in
      Running) log "Lima VM $VM_NAME is already running; reusing it" ;;
      Stopped)
        log "starting the stopped Lima VM $VM_NAME"
        limactl start --tty=false "$VM_NAME" || die "limactl start $VM_NAME failed" ;;
      *) die "Lima VM $VM_NAME is in state '$status'; run cluster-down, then cluster-up" ;;
    esac
  fi
  log "installing k3s $INSTALL_K3S_VERSION in $VM_NAME (skipped if already installed)"
  _lima_shell sudo env "INSTALL_K3S_VERSION=$INSTALL_K3S_VERSION" bash -s < "$demo/cluster/install-k3s.sh" ||
    die "installing k3s in $VM_NAME failed; see the messages above"
  port="$(_lima_api_port)" || exit 1
  _lima_shell sudo cat /etc/rancher/k3s/k3s.yaml | _provider_write_kubeconfig "https://127.0.0.1:$port"
  log "cluster ready: KUBECONFIG=$state/kubeconfig kubectl --context $PLAYGROUND_CONTEXT get nodes"
}

lima_down() {
  local info status marker state
  need limactl jq
  info="$(_lima_instance)" || exit 1
  if [ -z "$info" ]; then
    log "no Lima VM named $VM_NAME; nothing to delete"
  else
    IFS=$'\t' read -r status marker <<<"$info"
    _provider_require_marker "Lima VM" "$marker"
    log "deleting Lima VM $VM_NAME ($status)"
    limactl delete --force "$VM_NAME" || die "limactl delete $VM_NAME failed"
  fi
  _provider_remove_kubeconfig
  state="$(_provider_state_dir)" || exit 1
  rm -f "$state/lima.yaml"
}
