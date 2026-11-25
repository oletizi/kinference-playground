#!/usr/bin/env bash
# Install and uninstall the routing-policy demo. Source this (after
# lib/common.sh and lib/config.sh); do not execute. Call config_load first.
#
#   install_all <ctx>     check for conflicts, then install everything and wait
#                         until it is ready; rerunning it changes nothing
#   uninstall_all <ctx>   delete everything install recorded (own_cleanup)
#
# install_all, in order:
#   1. own_preflight: stop, changing nothing, if anything the playground would
#      create already exists without its record (lib/ownership.sh);
#   2. namespaces NAMESPACE and NAMESPACE-provider (the provider stand-in's);
#   3. Gateway API CRDs (the pinned standard-install.yaml, checked by sha256);
#   4. Helm releases gateway-crds, gateway, kinference-crds and kinference
#      (values/kinference.yaml), each named after its chart, in NAMESPACE;
#   5. the gateway's ClusterIP Service, the Gateway and the HTTPRoute;
#   6. the simulator copies copy-a and copy-b, the provider stand-in, the
#      worker sets and the pool;
#   7. bounded waits (INSTALL_WAIT_SECONDS, default 300, each) for the
#      simulators, the gateway, the worker sets, the provider and the pool;
#      a wait that runs out dies naming the resource.
# Each object is recorded as soon as it is created. Versions, the simulator
# image and the model name come from pins.env.
#
# Paths: the demo directory is INSTALL_DEMO_DIR, else the current directory
# (the demo's Justfile runs from it). It holds manifests/, values/, pins.env
# (unless PINS_FILE is set) and .state/.

_INSTALL_LIB="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/prereqs.sh
source "$_INSTALL_LIB/prereqs.sh"
# shellcheck source=lib/ownership.sh
source "$_INSTALL_LIB/ownership.sh"
# shellcheck source=lib/install_steps.sh
source "$_INSTALL_LIB/install_steps.sh"

INSTALL_PINS=(KINFERENCE_VERSION KINFERENCE_CHART_REPO GATEWAY_CHART_VERSION GATEWAY_CHART_REPO
  GWAPI_VERSION GWAPI_STANDARD_INSTALL_SHA256 SIM_IMAGE MODEL_NAME)

# _install_demo_dir: print the demo directory; die if it has no manifests/.
_install_demo_dir() {
  local dir="${INSTALL_DEMO_DIR:-$PWD}"
  [ -d "$dir/manifests" ] ||
    die "$dir/manifests not found; run this from a demo directory (just demo routing-policy install) or set INSTALL_DEMO_DIR"
  printf '%s\n' "$dir"
}

# _install_pins <demo-dir>: source pins.env and check every pin install uses.
_install_pins() {
  local pins="${PINS_FILE:-$1/pins.env}" p
  [ -f "$pins" ] || die "pins file not found: $pins"
  # shellcheck disable=SC1090
  source "$pins"
  for p in "${INSTALL_PINS[@]}"; do
    [ -n "${!p:-}" ] || die "$pins has no $p"
  done
}

# _install_check_namespace: NAMESPACE must be a DNS label short enough that
# NAMESPACE-provider is one too.
_install_check_namespace() {
  local max=$((63 - ${#OWN_PROVIDER_NS_SUFFIX}))
  [[ "$NAMESPACE" =~ ^[a-z0-9]([-a-z0-9]*[a-z0-9])?$ ]] && [ "${#NAMESPACE}" -le "$max" ] ||
    die "config.local.env: NAMESPACE='$NAMESPACE' must be lowercase letters, digits and '-', start and end with a letter or digit, and be at most $max characters (the provider stand-in uses $NAMESPACE$OWN_PROVIDER_NS_SUFFIX)"
}

install_all() {
  local ctx="${1:-}" dir PROVIDER_NAMESPACE COPY
  [ -n "$ctx" ] || die "usage: install_all <kube-context>"
  [ -n "${NAMESPACE:-}" ] || die "install_all: NAMESPACE is not set; call config_load first"
  need kubectl helm jq curl
  dir="$(_install_demo_dir)"
  _install_pins "$dir"
  _install_check_namespace
  PROVIDER_NAMESPACE="$NAMESPACE$OWN_PROVIDER_NS_SUFFIX"

  own_preflight "$ctx" "$NAMESPACE"

  _inst_namespace "$ctx" "$NAMESPACE"
  _inst_namespace "$ctx" "$PROVIDER_NAMESPACE"
  _inst_gateway_api "$ctx" "$dir/.state"
  _inst_helm "$ctx" "$NAMESPACE" gateway-crds "$GATEWAY_CHART_REPO" "$GATEWAY_CHART_VERSION"
  _inst_helm "$ctx" "$NAMESPACE" gateway "$GATEWAY_CHART_REPO" "$GATEWAY_CHART_VERSION"
  _inst_helm "$ctx" "$NAMESPACE" kinference-crds "$KINFERENCE_CHART_REPO" "$KINFERENCE_VERSION"
  _inst_helm "$ctx" "$NAMESPACE" kinference "$KINFERENCE_CHART_REPO" "$KINFERENCE_VERSION" \
    "$dir/values/kinference.yaml"

  _inst_render "$dir/manifests/gateway.yaml.tmpl" NAMESPACE |
    _inst_apply "$ctx" "$NAMESPACE" "the gateway and route" || exit 1
  for COPY in copy-a copy-b; do
    _inst_render "$dir/manifests/copy.yaml.tmpl" COPY NAMESPACE SIM_IMAGE MODEL_NAME |
      _inst_apply "$ctx" "$NAMESPACE" "simulator $COPY" || exit 1
  done
  _inst_render "$dir/manifests/provider-standin.yaml.tmpl" PROVIDER_NAMESPACE NAMESPACE SIM_IMAGE MODEL_NAME |
    _inst_apply "$ctx" "$PROVIDER_NAMESPACE" "the provider stand-in" || exit 1
  _inst_render "$dir/manifests/pool.yaml.tmpl" NAMESPACE PROVIDER_NAMESPACE MODEL_NAME |
    _inst_apply "$ctx" "$NAMESPACE" "the worker sets and pool" || exit 1

  _inst_rollout "$ctx" "$NAMESPACE" copy-a
  _inst_rollout "$ctx" "$NAMESPACE" copy-b
  _inst_rollout "$ctx" "$PROVIDER_NAMESPACE" provider-standin
  _inst_wait "$ctx" "$NAMESPACE" gateways.gateway.networking.k8s.io/kinference-gw Programmed
  _inst_rollout "$ctx" "$NAMESPACE" kinference-gw-gatewayd
  _inst_wait "$ctx" "$NAMESPACE" inferenceworkersets.kinference.buoyant.io/copy-a Ready
  _inst_wait "$ctx" "$NAMESPACE" inferenceworkersets.kinference.buoyant.io/copy-b Ready
  _inst_wait "$ctx" "$PROVIDER_NAMESPACE" inferenceproviders.kinference.buoyant.io/provider-standin Ready
  _inst_wait "$ctx" "$NAMESPACE" inferencepools.kinference.buoyant.io/inference-pool Accepted
  _inst_wait "$ctx" "$NAMESPACE" inferencepools.kinference.buoyant.io/inference-pool ResolvedRefs
  log "installed: Kinference $KINFERENCE_VERSION, gateway $GATEWAY_CHART_VERSION, simulators copy-a and copy-b and the provider stand-in serving $MODEL_NAME (context $ctx, namespaces $NAMESPACE and $PROVIDER_NAMESPACE)"
}

uninstall_all() {
  local ctx="${1:-}"
  [ -n "$ctx" ] || die "usage: uninstall_all <kube-context>"
  own_cleanup "$ctx"
  log "uninstalled everything the playground recorded (context $ctx)"
}
