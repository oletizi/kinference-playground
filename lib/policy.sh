#!/usr/bin/env bash
# Check, apply and inspect the demo's InferencePolicy. Source this (after
# lib/common.sh and lib/config.sh); do not execute. Call config_load first.
#
#   policy_check <file> [ctx]  run kinfctl check on the complete manifest and
#                              print kinfctl's own output unchanged. With a
#                              context, the pool, worker sets, providers and
#                              reference grants are read from that cluster
#                              and the policy is checked as if attached to
#                              the pool, so model and backend names are
#                              checked too. Returns kinfctl's exit status;
#                              fails with "no InferencePolicy was checked"
#                              if kinfctl exits 0 without having checked the
#                              file's InferencePolicy.
#   policy_apply <ctx> <file>  check the file against the pool, apply it in
#                              NAMESPACE, record it, attach it to the pool
#                              (spec.policyRef) and wait until it is in effect
#   policy_in_effect <ctx>     print name=, spec_sha256=, attached= and
#                              adopted= for the policy policy_apply last applied
#
# attached=yes: the pool's spec.policyRef names the policy.
# adopted=yes: the policy's Accepted condition is True and its
# observedGeneration equals metadata.generation, so Kinference has compiled
# the current spec. The pinned release reports both (Accepted, with the
# message "N rule(s) compiled; in force on pool(s) ..."); anything else is
# adopted=no.
#
# Paths: the demo directory is INSTALL_DEMO_DIR, else the current directory.
# kinfctl is <demo>/.state/bin/kinfctl (just demo routing-policy prereqs);
# the last applied policy's name is kept in <demo>/.state/applied-policy.

_POLICY_LIB="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/ownership.sh
source "$_POLICY_LIB/ownership.sh"

POLICY_POOL=inference-pool
POLICY_RES=inferencepolicies.kinference.buoyant.io
POLICY_POOL_RES=inferencepools.kinference.buoyant.io
# Field manager for spec.policyRef. Install applies the pool client-side from
# a manifest without policyRef, which leaves this field alone, so rerunning
# install keeps the policy attached.
POLICY_FIELD_MANAGER=kinference-playground-policy
# What kinfctl needs to check names against the pool: -A, because the
# provider stand-in and the ReferenceGrant that allows it are in another
# namespace.
POLICY_POOL_OBJECTS=inferencepools.kinference.buoyant.io,inferenceworkersets.kinference.buoyant.io,inferenceproviders.kinference.buoyant.io,referencegrants.gateway.networking.k8s.io

_policy_demo_dir() { printf '%s\n' "${INSTALL_DEMO_DIR:-$PWD}"; }

_policy_need_ns() {
  [ -n "${NAMESPACE:-}" ] || die "$1: NAMESPACE is not set; call config_load first"
}

# _policy_objects <file>: print each object in <file> as one compact JSON
# line {kind, name, namespace}. kubectl annotate --local reads the YAML
# without contacting a cluster and changes nothing (it removes an annotation
# from its own printed copy). Dies if kubectl cannot read the file.
_policy_objects() {
  local out
  out="$(kubectl annotate --local -f "$1" -o json kinference-playground-parse-)" ||
    return 1
  jq -c -s '.[] | {kind, name: .metadata.name, namespace: (.metadata.namespace // "")}' <<<"$out"
}

# _policy_id <file>: print the <namespace>/<name> of the file's one
# InferencePolicy (namespace NAMESPACE when the file sets none). Returns 1,
# printing why on stderr, if the file does not hold exactly one.
_policy_id() {
  local objs pols n ns
  if ! objs="$(_policy_objects "$1")"; then
    printf '%s holds no object kubectl can read\n' "$1" >&2
    return 1
  fi
  pols="$(jq -c 'select(.kind == "InferencePolicy")' <<<"$objs")" || return 1
  n="$(grep -c . <<<"$pols" || true)"
  if [ "$n" -ne 1 ]; then
    printf '%s holds %s InferencePolicy objects; it must hold exactly one\n' "$1" "$n" >&2
    return 1
  fi
  ns="$(jq -r '.namespace' <<<"$pols")" || return 1
  printf '%s/%s\n' "${ns:-$NAMESPACE}" "$(jq -r '.name' <<<"$pols")"
}

_policy_kinfctl() {
  local k
  k="$(_policy_demo_dir)/.state/bin/kinfctl"
  [ -x "$k" ] || die "kinfctl not found at $k; run: just demo routing-policy prereqs"
  printf '%s\n' "$k"
}

policy_check() {
  local file="${1:-}" ctx="${2:-}" k objs id json rc=0 args
  [ -n "$file" ] || die "usage: policy_check <file> [kube-context]"
  _policy_need_ns policy_check
  [ -f "$file" ] || die "policy file not found: $file"
  k="$(_policy_kinfctl)" || exit 1
  args=(check -n "$NAMESPACE")
  if [ -n "$ctx" ]; then
    objs="$(_policy_demo_dir)/.state/pool-objects.yaml"
    kubectl --context "$ctx" get "$POLICY_POOL_OBJECTS" -A -o yaml >"$objs" ||
      die "cannot read the pool and its destinations from the cluster (context $ctx); is the demo installed?"
    args+=(--pool "$NAMESPACE/$POLICY_POOL" "$objs")
  fi
  "$k" "${args[@]}" "$file" || rc=$?
  [ "$rc" -eq 0 ] || return "$rc"
  # kinfctl exited 0. Make sure it checked this file's InferencePolicy: an
  # input with nothing to check must not read as a passing check.
  id="$(_policy_id "$file")" || die "no InferencePolicy was checked: $file (see above)"
  json="$("$k" "${args[@]}" -o json "$file")" ||
    die "kinfctl check -o json failed on $file after the text check passed"
  jq -e --arg p "$id" 'any(.policies[]?; .policy == $p)' >/dev/null 2>&1 <<<"$json" ||
    die "no InferencePolicy was checked: kinfctl did not report checking $id from $file"
  return 0
}

# _policy_patch_ref <ctx> <name>: attach the policy to the pool.
_policy_patch_ref() {
  local patch
  patch="$(jq -c -n --arg n "$2" \
    '{spec: {policyRef: {group: "kinference.buoyant.io", kind: "InferencePolicy", name: $n}}}')" ||
    die "cannot build the policyRef patch"
  kubectl --context "$1" patch "$POLICY_POOL_RES" "$POLICY_POOL" -n "$NAMESPACE" --type merge \
    "--field-manager=$POLICY_FIELD_MANAGER" -p "$patch" >/dev/null ||
    die "cannot set spec.policyRef on pool $POLICY_POOL in namespace $NAMESPACE (context $1)"
}

policy_apply() {
  local ctx="${1:-}" file="${2:-}" id name objs n out rc=0 state deadline wait poll now
  [ -n "$ctx" ] && [ -n "$file" ] || die "usage: policy_apply <kube-context> <file>"
  _policy_need_ns policy_apply
  policy_check "$file" "$ctx" || die "kinfctl check reported problems in $file (above); not applying it"
  objs="$(_policy_objects "$file")" || die "kubectl cannot read $file"
  n="$(grep -c . <<<"$objs" || true)"
  [ "$n" -eq 1 ] && [ "$(jq -r '.kind' <<<"$objs")" = InferencePolicy ] ||
    die "$file must hold exactly one object, an InferencePolicy; it holds $n"
  id="$(_policy_id "$file")" || die "cannot read the InferencePolicy in $file"
  [ "${id%%/*}" = "$NAMESPACE" ] ||
    die "$file sets namespace ${id%%/*}; the policy must be in NAMESPACE ($NAMESPACE), next to the pool. Leave the namespace out"
  name="${id#*/}"

  out="$(kubectl --context "$ctx" apply -n "$NAMESPACE" -f "$file" -o name)" || rc=$?
  # Recorded as soon as kubectl reports it, so cleanup finds it.
  if [ -n "$out" ]; then own_record "$ctx" "$POLICY_RES/$NAMESPACE/$name"; fi
  [ "$rc" -eq 0 ] || die "kubectl apply of $file failed (context $ctx)"
  log "applied $out; recorded as $POLICY_RES/$NAMESPACE/$name"
  state="$(_policy_demo_dir)/.state"
  mkdir -p "$state"
  printf '%s\n' "$name" >"$state/applied-policy"

  _policy_patch_ref "$ctx" "$name"
  log "pool $POLICY_POOL: spec.policyRef names $name"

  wait="${POLICY_WAIT_SECONDS:-120}"; poll="${POLICY_POLL_SECONDS:-2}"
  deadline=$((SECONDS + wait))
  while :; do
    out="$(policy_in_effect "$ctx")" || exit 1
    if grep -qx 'attached=yes' <<<"$out" && grep -qx 'adopted=yes' <<<"$out"; then
      log "policy $name is in effect on pool $POLICY_POOL"
      printf '%s\n' "$out"
      return 0
    fi
    now=$SECONDS
    if [ "$now" -ge "$deadline" ]; then
      printf '%s\n' "$out" >&2
      die "policy $name was not in effect within ${wait}s (above); see: kubectl --context $ctx -n $NAMESPACE get $POLICY_RES $name -o yaml"
    fi
    sleep "$poll"
  done
}

# _policy_sha256: print the sha256 of standard input.
_policy_sha256() {
  local sum
  if command -v sha256sum >/dev/null 2>&1; then sum="$(sha256sum)" || return 1
  else sum="$(shasum -a 256)" || return 1; fi
  printf '%s\n' "${sum%% *}"
}

policy_in_effect() {
  local ctx="${1:-}" file name pol pool sha attached adopted
  [ -n "$ctx" ] || die "usage: policy_in_effect <kube-context>"
  _policy_need_ns policy_in_effect
  file="$(_policy_demo_dir)/.state/applied-policy"
  [ -f "$file" ] || die "no policy has been applied from this checkout ($file is missing); run: just demo routing-policy policy-apply"
  name="$(cat "$file")"
  [ -n "$name" ] || die "$file is empty"
  pol="$(kubectl --context "$ctx" get "$POLICY_RES" "$name" -n "$NAMESPACE" -o json)" ||
    die "cannot read InferencePolicy $name in namespace $NAMESPACE (context $ctx)"
  pool="$(kubectl --context "$ctx" get "$POLICY_POOL_RES" "$POLICY_POOL" -n "$NAMESPACE" -o json)" ||
    die "cannot read pool $POLICY_POOL in namespace $NAMESPACE (context $ctx)"
  sha="$(jq -cS '.spec' <<<"$pol" | _policy_sha256)" || die "cannot hash the spec of InferencePolicy $name"
  attached=no
  if jq -e --arg n "$name" '.spec.policyRef.name == $n and .spec.policyRef.kind == "InferencePolicy"' \
    >/dev/null <<<"$pool"; then attached=yes; fi
  adopted=no
  if jq -e '.metadata.generation as $g | any(.status.conditions[]?;
      .type == "Accepted" and .status == "True" and .observedGeneration == $g)' >/dev/null <<<"$pol"; then
    adopted=yes
  fi
  printf 'name=%s\nspec_sha256=%s\nattached=%s\nadopted=%s\n' "$name" "$sha" "$attached" "$adopted"
}
