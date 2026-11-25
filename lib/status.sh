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

# _status_conditions <ctx> <resource> <name> <condition>...: print
# "<cond>=<status> ..." for the object, or "not found".
_status_conditions() {
  local ctx="$1" res="$2" name="$3" json c s out=""
  shift 3
  json="$(kubectl --context "$ctx" get "$res" "$name" -n "$NAMESPACE" --ignore-not-found -o json)" ||
    die "cannot read $res/$name in namespace $NAMESPACE (context $ctx)"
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

  if [ ! -f "$(_policy_demo_dir)/.state/applied-policy" ]; then
    echo "policy: none applied by the playground (run: just demo routing-policy policy-apply)"
    return 0
  fi
  pie="$(policy_in_effect "$ctx")" || exit 1
  echo "policy:"
  while read -r w; do printf '  %s\n' "$w"; done <<<"$pie"
}
