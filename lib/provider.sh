#!/usr/bin/env bash
# Cluster providers. Source this (after lib/common.sh, lib/config.sh and
# lib/prereqs.sh); do not execute. Call config_load first.
#
#   provider_up           create or reuse the cluster for PROVIDER
#   provider_down         delete the playground's VM (existing: delete nothing)
#   provider_context      print the kube context later steps use
#   provider_kubeconfig   print the kubeconfig file later steps use; empty for
#                         existing (the reader's own kubeconfig)
#
# Later steps run:  KUBECONFIG=<provider_kubeconfig> kubectl --context <provider_context>
# (for existing, without setting KUBECONFIG).
#
# lima and libvirt create a VM named VM_NAME that carries the marker
# kinference-playground (a Lima template param, or the libvirt domain title).
# up and down refuse to touch a VM of that name without the marker. The VM's
# kubeconfig is written only to .state/kubeconfig, with a context named
# kinference-playground; ~/.kube/config is never read or written.
#
# Paths: cluster/ (install-k3s.sh, lima.yaml.tmpl) and pins.env (unless
# PINS_FILE is set) are in base/, and the state is in the root's .state/
# (lib/paths.sh), which every demo shares. PROVIDER_DEMO_DIR, when set,
# overrides both: it names one directory holding cluster/, pins.env and
# .state/.

PLAYGROUND_MARKER=kinference-playground
PLAYGROUND_CONTEXT=kinference-playground
# First host port tried for the forwarded Kubernetes API server.
PROVIDER_API_PORT_BASE="${PROVIDER_API_PORT_BASE:-16443}"

_PROVIDER_LIB="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/paths.sh
source "$_PROVIDER_LIB/paths.sh"

# _provider_demo_dir: print the directory holding cluster/ and pins.env
# (base/, or PROVIDER_DEMO_DIR); die if it has no cluster/.
_provider_demo_dir() {
  local dir="${PROVIDER_DEMO_DIR:-$(pg_base_dir)}"
  [ -f "$dir/cluster/install-k3s.sh" ] ||
    die "$dir/cluster/install-k3s.sh not found; the playground's base/ is incomplete, or PROVIDER_DEMO_DIR names the wrong directory"
  printf '%s\n' "$dir"
}

# _provider_state_dir: print the .state directory (the root's, or
# PROVIDER_DEMO_DIR's). Callers capture it (d="$(_provider_state_dir)" ||
# exit 1) rather than nesting it in another command's arguments, where its
# failure would be ignored.
_provider_state_dir() {
  local d
  d="$(_provider_demo_dir)" || exit 1
  if [ -n "${PROVIDER_DEMO_DIR:-}" ]; then printf '%s/.state\n' "$d"; else pg_state_dir; fi
}

# _provider_pins: source pins.env and check the VM pins exist.
_provider_pins() {
  local pins
  pins="${PINS_FILE:-$(_provider_demo_dir)/pins.env}"
  [ -f "$pins" ] || die "pins file not found: $pins"
  # shellcheck disable=SC1090
  source "$pins"
  [ -n "${INSTALL_K3S_VERSION:-}" ] || die "$pins has no INSTALL_K3S_VERSION"
}

# _provider_image_arch <uname-m>: print the pins.env suffix (AMD64 or ARM64).
_provider_image_arch() {
  case "$1" in
    x86_64|amd64) echo AMD64 ;;
    aarch64|arm64) echo ARM64 ;;
    *) die "no pinned VM image for architecture '$1'; pins.env has amd64 and arm64 images" ;;
  esac
}

# _provider_image <AMD64|ARM64>: set IMAGE_URL and IMAGE_SHA256 from the pins.
_provider_image() {
  local u="LIMA_IMAGE_URL_$1" s="LIMA_IMAGE_SHA256_$1"
  IMAGE_URL="${!u:-}"; IMAGE_SHA256="${!s:-}"
  [ -n "$IMAGE_URL" ] || die "pins.env has no $u"
  [ -n "$IMAGE_SHA256" ] || die "pins.env has no $s"
}

# _provider_gib <n>GiB: print n.
_provider_gib() {
  [[ "$1" =~ ^([1-9][0-9]*)GiB$ ]] || die "'$1' is not a size like 8GiB"
  printf '%s\n' "${BASH_REMATCH[1]}"
}

# _provider_free_port: print the first port from PROVIDER_API_PORT_BASE on
# that nothing on 127.0.0.1 accepts connections on.
_provider_free_port() {
  local p
  for ((p = PROVIDER_API_PORT_BASE; p < PROVIDER_API_PORT_BASE + 100; p++)); do
    if ! (exec 3<>"/dev/tcp/127.0.0.1/$p") 2>/dev/null; then
      printf '%s\n' "$p"; return 0
    fi
  done
  die "no free local port in $PROVIDER_API_PORT_BASE-$((PROVIDER_API_PORT_BASE + 99)) for the Kubernetes API"
}

# _provider_write_kubeconfig <server-url>: read a k3s kubeconfig on stdin and
# write it to .state/kubeconfig with the server URL replaced and the cluster,
# user and context renamed to kinference-playground.
_provider_write_kubeconfig() {
  local server="$1" state raw
  state="$(_provider_state_dir)" || exit 1
  mkdir -p "$state" || die "cannot create $state"
  raw="$(cat)"
  grep -q 'server: https://127.0.0.1:6443' <<<"$raw" ||
    die "the k3s kubeconfig from the VM has no 'server: https://127.0.0.1:6443' line; cannot rewrite it"
  (umask 077
    sed -E -e "s|server: https://127.0.0.1:6443|server: $server|" \
      -e "s/^( *-? *)(name|cluster|user|current-context): default$/\1\2: $PLAYGROUND_CONTEXT/" \
      <<<"$raw" > "$state/kubeconfig.tmp" && mv "$state/kubeconfig.tmp" "$state/kubeconfig") ||
    die "cannot write $state/kubeconfig"
  grep -q "current-context: $PLAYGROUND_CONTEXT" "$state/kubeconfig" ||
    die "the k3s kubeconfig from the VM did not have the expected 'default' context"
  log "kubeconfig written to $state/kubeconfig (context $PLAYGROUND_CONTEXT)"
}

# _provider_require_marker <kind> <marker-found>: die unless the VM named
# VM_NAME carries the playground's marker.
_provider_require_marker() {
  [ "$2" = "$PLAYGROUND_MARKER" ] && return 0
  die "a $1 named $VM_NAME already exists and lacks the marker $PLAYGROUND_MARKER, so the playground did not create it and will not touch it. Set another VM_NAME in config.local.env, or remove $VM_NAME yourself"
}

_provider_remove_kubeconfig() {
  local state
  state="$(_provider_state_dir)" || exit 1
  rm -f "$state/kubeconfig"
}

# _provider_require_loaded: die unless config_load ran.
_provider_require_loaded() {
  [ "${_CONFIG_LOADED:-0}" = 1 ] || die "provider: call config_load first"
}

# shellcheck source=lib/provider-lima.sh
source "$_PROVIDER_LIB/provider-lima.sh"
# shellcheck source=lib/provider-libvirt.sh
source "$_PROVIDER_LIB/provider-libvirt.sh"
# shellcheck source=lib/provider-existing.sh
source "$_PROVIDER_LIB/provider-existing.sh"

_provider_dispatch() {
  local op="$1"
  _provider_require_loaded
  case "$PROVIDER" in
    lima|libvirt|existing) "${PROVIDER}_$op" ;;
    *) die "PROVIDER='$PROVIDER' is not valid; use one of: lima, libvirt, existing" ;;
  esac
}

provider_up() { _provider_dispatch up; }
# provider_down also drops .state/applied-policy and .state/detached-policy,
# the hints naming the policy this checkout last applied or detached
# (lib/policy.sh); the pool's policyRef in the cluster stays the record of
# what is in effect.
provider_down() {
  local state
  state="$(_provider_state_dir)" || exit 1
  _provider_dispatch down
  rm -f "$state/applied-policy" "$state/detached-policy"
}

provider_context() {
  _provider_require_loaded
  case "$PROVIDER" in
    existing) printf '%s\n' "$KUBE_CONTEXT" ;;
    lima|libvirt) printf '%s\n' "$PLAYGROUND_CONTEXT" ;;
    *) die "PROVIDER='$PROVIDER' is not valid; use one of: lima, libvirt, existing" ;;
  esac
}

provider_kubeconfig() {
  local state
  _provider_require_loaded
  case "$PROVIDER" in
    existing) ;;
    lima|libvirt) state="$(_provider_state_dir)" || exit 1; printf '%s/kubeconfig\n' "$state" ;;
    *) die "PROVIDER='$PROVIDER' is not valid; use one of: lima, libvirt, existing" ;;
  esac
}
