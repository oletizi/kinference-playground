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
#                              checked too. Status codes:
#                                0  kinfctl found nothing to fix
#                                1  kinfctl reported findings (E or W): the
#                                   policy is rejected (returned)
#                                2  kinfctl could not check the input (a usage
#                                   error, or no InferencePolicy among the
#                                   inputs): NOT a rejection (returned)
#                                3  policy_check's own error, with an [error]
#                                   line: no NAMESPACE, a missing file or
#                                   kinfctl, a failed pool fetch, a file
#                                   kubectl cannot read, or kinfctl exiting 0
#                                   without having checked the file's
#                                   InferencePolicy ("no InferencePolicy was
#                                   checked"). Code 3 EXITS the shell, like
#                                   die; run policy_check in a subshell to go
#                                   on after it.
#   policy_apply <ctx> <file>  refuse unless install recorded NAMESPACE and
#                              the pool; then check the file against the pool,
#                              apply it in NAMESPACE, record it, attach it to
#                              the pool (spec.policyRef) and wait until it is
#                              in effect
#   policy_detach <ctx>        refuse, changing nothing, unless install
#                              recorded NAMESPACE and the pool and the pool's
#                              spec.policyRef is set; then remove policyRef (a
#                              JSON patch that first tests the name it read),
#                              check the pool has none, and record what it
#                              detached in .state/detached-policy, then wait
#                              until the pool reports Accepted and
#                              ResolvedRefs at its new generation (bounded by
#                              POLICY_WAIT_SECONDS). With no
#                              policyRef, Kinference does basic model routing.
#                              The policy object stays in the cluster
#                              (uninstall deletes it); its demo's policy-apply
#                              attaches it again
#   policy_in_effect <ctx> [name]  see lib/policy_effect.sh
#
# Paths: the state is in the playground root's .state/ (lib/paths.sh), or
# in INSTALL_DEMO_DIR/.state when that is set.
# kinfctl is .state/bin/kinfctl (just demo routing-policy prereqs).
# .state/applied-policy names the policy this checkout last applied, and
# .state/detached-policy the policyRef policy-detach last removed; both are
# only hints (the pool's spec.policyRef is what is in effect), and uninstall
# and cluster-down remove them.

_POLICY_LIB="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/paths.sh
source "$_POLICY_LIB/paths.sh"
# shellcheck source=lib/ownership.sh
source "$_POLICY_LIB/ownership.sh"
# shellcheck source=lib/policy_effect.sh
source "$_POLICY_LIB/policy_effect.sh"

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

# _policy_demo_dir: print the directory whose .state/ the policy steps use:
# the playground root, or INSTALL_DEMO_DIR.
_policy_demo_dir() { printf '%s\n' "${INSTALL_DEMO_DIR:-$(pg_root)}"; }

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
    printf 'no InferencePolicy was checked: %s holds no object kubectl can read\n' "$1" >&2
    return 1
  fi
  pols="$(jq -c 'select(.kind == "InferencePolicy")' <<<"$objs")" || return 1
  n="$(grep -c . <<<"$pols" || true)"
  if [ "$n" -eq 0 ]; then
    printf 'no InferencePolicy was checked: %s holds no InferencePolicy\n' "$1" >&2
    return 1
  fi
  if [ "$n" -ne 1 ]; then
    printf '%s holds %s InferencePolicy objects; the playground checks and applies one policy per file\n' "$1" "$n" >&2
    return 1
  fi
  ns="$(jq -r '.namespace' <<<"$pols")" || return 1
  printf '%s/%s\n' "${ns:-$NAMESPACE}" "$(jq -r '.name' <<<"$pols")"
}

# _policy_fail <msg>: policy_check's own error: print it and exit 3, so a
# caller never takes it for kinfctl's findings (1) or unusable input (2).
_policy_fail() {
  printf '[error] %s\n' "$*" >&2
  exit 3
}

_policy_kinfctl() {
  local k
  k="$(_policy_demo_dir)/.state/bin/kinfctl"
  [ -x "$k" ] || _policy_fail "kinfctl not found at $k; run: just demo routing-policy prereqs"
  printf '%s\n' "$k"
}

policy_check() {
  local file="${1:-}" ctx="${2:-}" k objs id json rc=0 args
  [ -n "$file" ] || _policy_fail "usage: policy_check <file> [kube-context]"
  [ -n "${NAMESPACE:-}" ] || _policy_fail "policy_check: NAMESPACE is not set; call config_load first"
  [ -f "$file" ] || _policy_fail "policy file not found: $file"
  k="$(_policy_kinfctl)" || exit 3
  args=(check -n "$NAMESPACE")
  if [ -n "$ctx" ]; then
    objs="$(_policy_demo_dir)/.state/pool-objects.yaml"
    kubectl --context "$ctx" get "$POLICY_POOL_OBJECTS" -A -o yaml >"$objs" ||
      _policy_fail "cannot read the pool and its destinations from the cluster (context $ctx); is the demo installed (just demo routing-policy install)?"
    args+=(--pool "$NAMESPACE/$POLICY_POOL" "$objs")
  fi
  "$k" "${args[@]}" "$file" || rc=$?
  case "$rc" in
    0) ;;
    1|2) return "$rc" ;;
    *) _policy_fail "kinfctl exited $rc on $file, which is neither findings (1) nor unusable input (2)" ;;
  esac
  # kinfctl exited 0. Make sure it checked this file's InferencePolicy: an
  # input with nothing to check must not read as a passing check.
  # On failure the captured text is the reason (kubectl's and _policy_id's).
  # On success the id is the last line (after any kubectl warnings).
  if ! id="$(_policy_id "$file" 2>&1)"; then _policy_fail "$id"; fi
  id="${id##*$'\n'}"
  json="$("$k" "${args[@]}" -o json "$file")" ||
    _policy_fail "kinfctl check -o json failed on $file after the text check passed"
  jq -e --arg p "$id" 'any(.policies[]?; .policy == $p)' >/dev/null 2>&1 <<<"$json" ||
    _policy_fail "no InferencePolicy was checked: kinfctl did not report checking $id from $file"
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

# _policy_owned_uid <ctx> <file> <name> <entry>: before applying, follow
# install's rule (never adopt what the playground did not create). Print the
# live policy's uid when it exists and is the one the playground recorded;
# print nothing when no policy of that name exists; die otherwise.
_policy_owned_uid() {
  local ctx="$1" file="$2" name="$3" entry="$4" live recorded fix
  live="$(kubectl --context "$ctx" get "$POLICY_RES" "$name" -n "$NAMESPACE" --ignore-not-found \
    -o 'jsonpath={.metadata.uid}')" || die "cannot read $POLICY_RES $name in namespace $NAMESPACE (context $ctx)"
  [ -n "$live" ] || return 0
  _own_load "$ctx"
  fix="policy-apply changed nothing. If that policy is yours to remove, delete it (kubectl --context $ctx -n $NAMESPACE delete $POLICY_RES $name) and run policy-apply again; otherwise give your policy another metadata.name in $file"
  _own_recorded "$entry" "$_OWN_REC" ||
    die "$entry already exists and the playground did not create it. $fix"
  recorded="$(_own_uid_of "$entry" "$_OWN_UIDS")"
  [ "$recorded" = "$live" ] ||
    die "$entry is not the object the playground created: its uid is $live, and the playground recorded ${recorded:-none} (it was deleted and created again, or recorded by an older playground). $fix"
  printf '%s\n' "$live"
}

# _policy_need_owned_pool <ctx> [verb]: die, changing nothing, unless the
# ownership record holds NAMESPACE and the pool, that is, install created
# both. A pool of the same name that someone else made is never patched.
# <verb> is the recipe (policy-apply, the default, or policy-detach).
_policy_need_owned_pool() {
  local ctx="$1" verb="${2:-policy-apply}" e missing=() what
  _own_load "$ctx"
  for e in "namespace/$NAMESPACE" "$POLICY_POOL_RES/$NAMESPACE/$POLICY_POOL"; do
    _own_recorded "$e" "$_OWN_REC" || missing+=("$e")
  done
  [ "${#missing[@]}" -eq 0 ] && return 0
  what="attaches only to"
  [ "$verb" = policy-apply ] || what="changes only"
  die "$verb $what the pool install created, and these are not in the playground's ownership record: ${missing[*]} (context $ctx). $verb changed nothing. Run install first: just demo routing-policy install"
}

policy_apply() {
  local ctx="${1:-}" file="${2:-}" id name objs n out rc=0 state deadline wait poll now entry live uid verb
  [ -n "$ctx" ] && [ -n "$file" ] || die "usage: policy_apply <kube-context> <file>"
  _policy_need_ns policy_apply
  _policy_need_owned_pool "$ctx"
  policy_check "$file" "$ctx" || die "kinfctl check reported problems in $file (above); not applying it"
  objs="$(_policy_objects "$file")" || die "kubectl cannot read $file"
  n="$(grep -c . <<<"$objs" || true)"
  [ "$n" -eq 1 ] && [ "$(jq -r '.kind' <<<"$objs")" = InferencePolicy ] ||
    die "$file must hold exactly one object, an InferencePolicy; it holds $n"
  id="$(_policy_id "$file")" || die "cannot read the InferencePolicy in $file"
  [ "${id%%/*}" = "$NAMESPACE" ] ||
    die "$file sets namespace ${id%%/*}; the policy must be in NAMESPACE ($NAMESPACE), next to the pool. Leave the namespace out"
  name="${id#*/}"

  entry="$POLICY_RES/$NAMESPACE/$name"
  live="$(_policy_owned_uid "$ctx" "$file" "$name" "$entry")" || exit 1

  # No policy of that name: create, which fails if one appears meanwhile, so
  # a policy someone else made is never patched. Our own recorded one: apply.
  if [ -n "$live" ]; then
    verb=apply
    out="$(kubectl --context "$ctx" apply -n "$NAMESPACE" -f "$file" -o json)" || rc=$?
  else
    verb=create
    out="$(kubectl --context "$ctx" create -n "$NAMESPACE" -f "$file" --save-config -o json)" || rc=$?
  fi
  uid=""
  if [ -n "$out" ]; then uid="$(jq -r '.metadata.uid // empty' <<<"$out" 2>/dev/null || true)"; fi
  if [ -n "$live" ] && [ -n "$uid" ] && [ "$uid" != "$live" ]; then
    die "kubectl apply of $file changed $entry with uid $uid, but the one checked just before had uid $live; it was replaced meanwhile. Check it with: kubectl --context $ctx -n $NAMESPACE get $POLICY_RES $name -o yaml"
  fi
  # Recorded, with its uid, as soon as kubectl reports it, so cleanup finds it.
  if [ -n "$uid" ]; then own_record_uid "$ctx" "$entry" "$uid"; fi
  if [ "$rc" -ne 0 ]; then
    # A failed create: if a policy of that name appeared meanwhile, refuse it
    # as if it had been there at the check.
    if [ "$verb" = create ]; then _policy_owned_uid "$ctx" "$file" "$name" "$entry" >/dev/null || exit 1; fi
    die "kubectl $verb of $file failed (context $ctx)"
  fi
  [ -n "$uid" ] || die "kubectl $verb of $file did not report the object's uid (context $ctx); not recorded"
  if [ "$verb" = create ]; then verb=created; else verb=applied; fi
  log "$verb InferencePolicy $NAMESPACE/$name (uid $uid); recorded as $entry"
  state="$(_policy_demo_dir)/.state"
  mkdir -p "$state"
  printf '%s\n' "$name" >"$state/applied-policy"

  _policy_patch_ref "$ctx" "$name"
  log "pool $POLICY_POOL: spec.policyRef names $name"

  wait="${POLICY_WAIT_SECONDS:-120}"; poll="${POLICY_POLL_SECONDS:-2}"
  deadline=$((SECONDS + wait))
  while :; do
    out="$(policy_in_effect "$ctx" "$name")" || exit 1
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

policy_detach() {
  local ctx="${1:-}" pool raw patch state
  [ "$#" -eq 1 ] && [ -n "$ctx" ] || die "usage: policy_detach <kube-context>"
  _policy_need_ns policy_detach
  _policy_need_owned_pool "$ctx" policy-detach
  pool="$(_policy_read_pool "$ctx")" || exit 1
  raw="$(_policy_ref_raw "$pool")" || die "cannot read spec.policyRef of pool $POLICY_POOL"
  [ -n "$raw" ] ||
    die "pool $POLICY_POOL in namespace $NAMESPACE has no spec.policyRef: no policy is attached, so there is nothing to detach (context $ctx). policy-detach changed nothing"
  # The test guards against a policyRef changed since the read.
  patch="$(jq -c -n --arg n "${raw##*/}" \
    '[{op: "test", path: "/spec/policyRef/name", value: $n}, {op: "remove", path: "/spec/policyRef"}]')" ||
    die "cannot build the policyRef patch"
  kubectl --context "$ctx" patch "$POLICY_POOL_RES" "$POLICY_POOL" -n "$NAMESPACE" --type json \
    "--field-manager=$POLICY_FIELD_MANAGER" -p "$patch" >/dev/null ||
    die "cannot remove spec.policyRef from pool $POLICY_POOL in namespace $NAMESPACE (context $ctx); it named $raw. If it changed meanwhile, run policy-detach again"
  pool="$(_policy_read_pool "$ctx")" || exit 1
  [ -z "$(_policy_ref_raw "$pool")" ] ||
    die "pool $POLICY_POOL in namespace $NAMESPACE still has spec.policyRef after the patch: $(_policy_ref_raw "$pool") (context $ctx)"
  state="$(_policy_demo_dir)/.state"
  mkdir -p "$state" || die "cannot create $state"
  printf '%s\n' "$raw" >"$state/detached-policy" || die "cannot write $state/detached-policy"
  log "pool $POLICY_POOL: spec.policyRef removed (it named $raw); recorded in $state/detached-policy. Kinference now does basic model routing. The policy itself is still in the cluster (uninstall deletes what the playground recorded); to attach it again, run its demo's policy-apply, e.g. just demo routing-policy policy-apply"
  _policy_wait_pool_current "$ctx" "$pool"
}

# _policy_pool_stale <pool-json>: nothing when the pool's Accepted and
# ResolvedRefs are True at its metadata.generation; else why not. A True
# condition from the generation before a change says nothing about it.
_policy_pool_stale() {
  jq -r '(.metadata.generation // "none") as $g | [("Accepted", "ResolvedRefs") as $c
    | ([.status.conditions[]? | select(.type == $c)][0] // {}) as $x
    | select(($x.status // "") != "True" or ($x.observedGeneration // "none") != $g or $g == "none")
    | "\($c) is \($x.status // "not-reported") at observedGeneration \($x.observedGeneration // "none"), but the pool is at generation \($g)"]
    | first // empty' <<<"$1" || die "cannot read the conditions of pool $POLICY_POOL"
}

# _policy_wait_pool_current <ctx> <pool-json>: wait, bounded by
# POLICY_WAIT_SECONDS (default 120), until Kinference reports the pool's
# Accepted and ResolvedRefs at its current generation, reading the pool again
# each time; a scenario started before that refuses the pool as not ready.
_policy_wait_pool_current() {
  local ctx="$1" pool="$2" wait poll deadline why
  wait="${POLICY_WAIT_SECONDS:-120}"; poll="${POLICY_POLL_SECONDS:-2}"
  deadline=$((SECONDS + wait))
  while :; do
    why="$(_policy_pool_stale "$pool")" || exit 1
    if [ -z "$why" ]; then
      log "pool $POLICY_POOL: Accepted and ResolvedRefs at its current generation ($(jq -r '.metadata.generation' <<<"$pool"))"
      return 0
    fi
    if [ "$SECONDS" -ge "$deadline" ]; then
      die "pool $POLICY_POOL in namespace $NAMESPACE did not report Accepted and ResolvedRefs at its current generation within ${wait}s: $why (context $ctx); see: kubectl --context $ctx -n $NAMESPACE get $POLICY_POOL_RES $POLICY_POOL -o yaml"
    fi
    sleep "$poll"
    pool="$(_policy_read_pool "$ctx")" || exit 1
  done
}
