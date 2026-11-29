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
#      worker sets and the pool. The pool's destinations are the three base
#      ones (base/manifests/pool.yaml.tmpl) plus every destination a demo's
#      additions recorded (lib/additions.sh), so rerunning install never
#      drops a demo's destinations; before anything changes, a live pool
#      destination that is neither is a conflict that stops the install;
#   7. bounded waits (INSTALL_WAIT_SECONDS, default 300, each) for the
#      simulators, the gateway, the worker sets, the provider and the pool;
#      the worker sets' Ready and the pool's Accepted and ResolvedRefs count
#      only when observed at the object's current generation (a rerun's
#      re-applied pool is True from before until Kinference reconciles it);
#      a wait that runs out dies naming the resource.
# Each object is recorded as soon as it is created. Versions, the simulator
# image and the model name come from pins.env.
#
# Paths: manifests/, values/ and pins.env (unless PINS_FILE is set) are in
# base/, and the state is in the root's .state/ (lib/paths.sh), which every
# demo shares. INSTALL_DEMO_DIR, when set, overrides both: it names one
# directory holding manifests/, values/, pins.env and .state/.

_INSTALL_LIB="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/paths.sh
source "$_INSTALL_LIB/paths.sh"
# shellcheck source=lib/prereqs.sh
source "$_INSTALL_LIB/prereqs.sh"
# shellcheck source=lib/ownership.sh
source "$_INSTALL_LIB/ownership.sh"
# shellcheck source=lib/install_steps.sh
source "$_INSTALL_LIB/install_steps.sh"
# shellcheck source=lib/additions.sh
source "$_INSTALL_LIB/additions.sh"

INSTALL_PINS=(KINFERENCE_VERSION KINFERENCE_CHART_REPO GATEWAY_CHART_VERSION GATEWAY_CHART_REPO
  GWAPI_VERSION GWAPI_STANDARD_INSTALL_SHA256 SIM_IMAGE MODEL_NAME)

# _install_demo_dir: print the directory holding manifests/, values/ and
# pins.env (base/, or INSTALL_DEMO_DIR); die if it has no manifests/.
_install_demo_dir() {
  local dir="${INSTALL_DEMO_DIR:-$(pg_base_dir)}"
  [ -d "$dir/manifests" ] ||
    die "$dir/manifests not found; the playground's base/ is incomplete, or INSTALL_DEMO_DIR names the wrong directory"
  printf '%s\n' "$dir"
}

# _install_state_dir: print the .state directory (the root's, or
# INSTALL_DEMO_DIR's).
_install_state_dir() {
  if [ -n "${INSTALL_DEMO_DIR:-}" ]; then printf '%s/.state\n' "$INSTALL_DEMO_DIR"; else pg_state_dir; fi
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

install_all() {
  local ctx="${1:-}" dir state pool PROVIDER_NAMESPACE COPY
  [ -n "$ctx" ] || die "usage: install_all <kube-context>"
  [ -n "${NAMESPACE:-}" ] || die "install_all: NAMESPACE is not set; call config_load first"
  need kubectl helm jq curl
  dir="$(_install_demo_dir)"
  state="$(_install_state_dir)"
  _install_pins "$dir"
  # config_load has checked that NAMESPACE leaves room for this suffix.
  PROVIDER_NAMESPACE="$NAMESPACE$OWN_PROVIDER_NS_SUFFIX"

  own_preflight "$ctx" "$NAMESPACE"
  _add_base_pool_check "$ctx"

  _inst_namespace "$ctx" "$NAMESPACE"
  _inst_namespace "$ctx" "$PROVIDER_NAMESPACE"
  _inst_gateway_api "$ctx" "$state"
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
  pool="$(_inst_render "$dir/manifests/pool.yaml.tmpl" NAMESPACE PROVIDER_NAMESPACE MODEL_NAME)" || exit 1
  pool="$(_add_pool_manifest "$pool" "$ctx")" || exit 1
  printf '%s\n' "$pool" | _inst_apply "$ctx" "$NAMESPACE" "the worker sets and pool" || exit 1

  _inst_rollout "$ctx" "$NAMESPACE" copy-a
  _inst_rollout "$ctx" "$NAMESPACE" copy-b
  _inst_rollout "$ctx" "$PROVIDER_NAMESPACE" provider-standin
  _inst_wait "$ctx" "$NAMESPACE" gateways.gateway.networking.k8s.io/kinference-gw Programmed
  _inst_rollout "$ctx" "$NAMESPACE" kinference-gw-gatewayd
  # The worker sets and the pool were just applied, and a rerun may change
  # the pool's destinations: a condition counts only at the object's current
  # generation (_add_wait_current, lib/additions.sh), never a True left over
  # from the generation before.
  _add_wait_current "$ctx" "$ADD_IWS_RES" copy-a Ready "worker set"
  _add_wait_current "$ctx" "$ADD_IWS_RES" copy-b Ready "worker set"
  _inst_wait "$ctx" "$PROVIDER_NAMESPACE" inferenceproviders.kinference.buoyant.io/provider-standin Ready
  _add_wait_current "$ctx" "$ADD_POOL_RES" "$ADD_POOL" Accepted pool
  _add_wait_current "$ctx" "$ADD_POOL_RES" "$ADD_POOL" ResolvedRefs pool
  log "installed: Kinference $KINFERENCE_VERSION, gateway $GATEWAY_CHART_VERSION, simulators copy-a and copy-b and the provider stand-in serving $MODEL_NAME (context $ctx, namespaces $NAMESPACE and $PROVIDER_NAMESPACE)"
}

uninstall_all() {
  local ctx="${1:-}" dir state
  [ -n "$ctx" ] || die "usage: uninstall_all <kube-context>"
  dir="$(_install_demo_dir)" || exit 1
  state="$(_install_state_dir)" || exit 1
  own_cleanup "$ctx"
  # The applied policy went with the cluster objects; drop the hints that
  # name it (.state/applied-policy and .state/detached-policy, see lib/policy.sh).
  rm -f "$state/applied-policy" "$state/detached-policy"
  log "uninstalled everything the playground recorded (context $ctx)"
}
