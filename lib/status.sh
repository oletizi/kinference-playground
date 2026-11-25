#!/usr/bin/env bash
# What is installed and which policy is in effect. Source this (after
# lib/common.sh, lib/config.sh and lib/policy.sh); do not execute. Call
# config_load first.
#
#   status_print <ctx>   print the provider and context, every object in the
#                        playground's ownership record, the readiness of the
#                        worker sets and the pool, and policy_in_effect.
#                        Reads only; changes nothing.

STATUS_IWS_RES=inferenceworkersets.kinference.buoyant.io
STATUS_WORKER_SETS=(copy-a copy-b)

# _status_no_type <ctx> <resource>: true if the cluster has no CRD named
# <resource> (after uninstall, for example). Asked only after a get of that
# type failed, so a failure for any other reason still stops status.
_status_no_type() {
  local crd
  crd="$(kubectl --context "$1" get crd "$2" --ignore-not-found -o name)" || return 1
  [ -z "$crd" ]
}

# _status_conditions <ctx> <resource> <name> <condition>...: print
# "<cond>=<status> ..." for the object, "not found", or "not installed" when
# the cluster has no such resource type.
_status_conditions() {
  local ctx="$1" res="$2" name="$3" json c s out=""
  shift 3
  if ! json="$(kubectl --context "$ctx" get "$res" "$name" -n "$NAMESPACE" --ignore-not-found -o json)"; then
    if _status_no_type "$ctx" "$res"; then
      echo "not installed (no $res in the cluster)"
      return 0
    fi
    die "cannot read $res/$name in namespace $NAMESPACE (context $ctx)"
  fi
  if [ -z "$json" ]; then
    echo "not found"
    return 0
  fi
  for c in "$@"; do
    s="$(jq -r --arg c "$c" '[.status.conditions[]? | select(.type == $c) | .status][0] // "not reported"' <<<"$json")" ||
      die "cannot read the conditions of $res/$name"
    out+="$c=$s "
  done
  printf '%s\n' "${out% }"
}

status_print() {
  local ctx="${1:-}" rec w s pie
  [ -n "$ctx" ] || die "usage: status_print <kube-context>"
  [ -n "${NAMESPACE:-}" ] || die "status_print: NAMESPACE is not set; call config_load first"
  printf 'provider: %s\ncontext: %s\nnamespace: %s\n' "${PROVIDER:-}" "$ctx" "$NAMESPACE"

  rec="$(_own_read_record "$ctx" "$NAMESPACE")" || exit 1
  if [ -z "$rec" ]; then
    echo "playground objects: nothing recorded (run: just demo routing-policy install)"
  else
    printf 'playground objects (%s recorded):\n' "$(grep -c . <<<"$rec")"
    while read -r w; do printf '  %s\n' "$w"; done <<<"$rec"
  fi

  for w in "${STATUS_WORKER_SETS[@]}"; do
    s="$(_status_conditions "$ctx" "$STATUS_IWS_RES" "$w" Ready)" || exit 1
    printf 'worker set %s: %s\n' "$w" "$s"
  done
  s="$(_status_conditions "$ctx" "$POLICY_POOL_RES" "$POLICY_POOL" Accepted ResolvedRefs)" || exit 1
  printf 'pool %s: %s\n' "$POLICY_POOL" "$s"

  _status_policies "$ctx"
}

# _status_one_policy <ctx> <name>: policy_in_effect for <name>, indented, or
# one line saying it is not in the cluster.
_status_one_policy() {
  local pie w
  pie="$(policy_in_effect "$1" "$2")" || exit 1
  if grep -qx 'found=no' <<<"$pie"; then
    printf '  %s: not found (re-run policy-apply)\n' "$2"
    return 0
  fi
  while read -r w; do printf '  %s\n' "$w"; done <<<"$pie"
}

# _status_policies <ctx>: the policy the pool's spec.policyRef names (what is
# in effect, if anything), and the one this checkout last applied when that
# is another policy. .state/applied-policy is only a hint.
_status_policies() {
  local ctx="$1" pool raw ref hint="" f
  if ! pool="$(kubectl --context "$ctx" get "$POLICY_POOL_RES" "$POLICY_POOL" -n "$NAMESPACE" --ignore-not-found -o json)"; then
    if _status_no_type "$ctx" "$POLICY_POOL_RES"; then
      echo "policy: unknown (no $POLICY_POOL_RES in the cluster)"
      return 0
    fi
    die "cannot read pool $POLICY_POOL in namespace $NAMESPACE (context $ctx)"
  fi
  f="$(_policy_demo_dir)/.state/applied-policy"
  if [ -f "$f" ]; then hint="$(cat "$f")"; fi
  if [ -z "$pool" ]; then
    echo "policy: unknown (pool $POLICY_POOL not found)"
    return 0
  fi
  raw="$(_policy_ref_raw "$pool")" || die "cannot read spec.policyRef of pool $POLICY_POOL"
  ref="$(_policy_ref_name "$pool")" || die "cannot read spec.policyRef of pool $POLICY_POOL"
  if [ -z "$raw" ]; then
    echo "policy (the pool's policyRef): none"
  elif [ -z "$ref" ]; then
    echo "policy (the pool's policyRef): $raw, which is not a $POLICY_GROUP InferencePolicy"
  else
    echo "policy (the pool's policyRef): $ref"
    _status_one_policy "$ctx" "$ref"
  fi
  if [ -n "$hint" ] && [ "$hint" != "$ref" ]; then
    echo "last applied from this checkout: $hint (not the policy the pool references)"
    _status_one_policy "$ctx" "$hint"
  fi
}
