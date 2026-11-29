load policy_helpers

# policy-detach (lib/policy.sh policy_detach): unsets the pool's
# spec.policyRef so Kinference does basic model routing, records what it
# detached, and leaves the policy itself in the cluster. It refuses, changing
# nothing, when no policy is attached or the pool is not the one install
# created. Every assertion uses a failing helper or `|| return 1` (see
# test/helpers.bash).

setup() {
  own_setup
  setup_policy
}

POOL_GET="get $POOL_RES inference-pool -n kpg -o json"
DETACH_PATCH='[{"op":"test","path":"/spec/policyRef/name","value":"sensitive-local"},{"op":"remove","path":"/spec/policyRef"}]'
DETACH_KEY="patch $POOL_RES inference-pool -n kpg --type json --field-manager=kinference-playground-policy -p $DETACH_PATCH"

# detached_pool <generation> <observed-generation>: the pool with no
# policyRef, at <generation>, its Accepted and ResolvedRefs True at
# <observed-generation>.
detached_pool() {
  jq -cn --argjson g "$1" --argjson o "$2" '{metadata: {name: "inference-pool", generation: $g}, spec: {},
    status: {conditions: [{type: "Accepted", status: "True", observedGeneration: $o},
                          {type: "ResolvedRefs", status: "True", observedGeneration: $o}]}}'
}

# no_ref_after: the pool's second read (after the patch) has no policyRef,
# and Kinference has already observed that generation.
no_ref_after() {
  reply_nth 2 kubectl "$POOL_GET" "$(detached_pool 5 5)"
}

@test "policy_detach unsets the pool's policyRef, records what it detached and leaves the policy" {
  record namespace/kpg "$POOL_ENTRY"
  pool_ref sensitive-local
  no_ref_after
  pol "policy_detach ctx-a"
  assert_status 0 || return 1
  grep -qxF -- "kubectl --context ctx-a $DETACH_KEY" "$STUB_CALL_LOG" ||
    { echo "no call: kubectl --context ctx-a $DETACH_KEY" >&2; cat "$STUB_CALL_LOG" >&2; return 1; }
  assert_eq "kinference.buoyant.io/InferencePolicy/sensitive-local" "$(cat "$DEMO/.state/detached-policy")" || return 1
  assert_output_has "pool inference-pool: spec.policyRef removed (it named kinference.buoyant.io/InferencePolicy/sensitive-local)" || return 1
  assert_output_has "The policy itself is still in the cluster" || return 1
  refute_log " delete " || return 1
  refute_log " apply "
}

# A scenario run right after policy-detach checks the pool's conditions at
# its current generation; on a cluster Kinference reports the new generation
# a moment after the patch, so policy-detach waits for it.
@test "policy_detach waits until the pool reports Accepted and ResolvedRefs at its new generation" {
  record namespace/kpg "$POOL_ENTRY"
  pool_ref sensitive-local
  reply_nth 2 kubectl "$POOL_GET" "$(detached_pool 5 4)"
  reply_nth 3 kubectl "$POOL_GET" "$(detached_pool 5 4)"
  reply_nth 4 kubectl "$POOL_GET" "$(detached_pool 5 5)"
  pol "policy_detach ctx-a"
  assert_status 0 || return 1
  assert_output_has "pool inference-pool: Accepted and ResolvedRefs at its current generation (5)" || return 1
  assert_eq 4 "$(grep -cxF -- "kubectl --context ctx-a $POOL_GET" "$STUB_CALL_LOG")"
}

@test "policy_detach dies naming the generations when the pool does not catch up in time" {
  record namespace/kpg "$POOL_ENTRY"
  pool_ref sensitive-local
  reply_nth 2 kubectl "$POOL_GET" "$(detached_pool 5 4)"
  reply_nth 3 kubectl "$POOL_GET" "$(detached_pool 5 4)"
  pol "POLICY_WAIT_SECONDS=0; policy_detach ctx-a"
  assert_status 1 || return 1
  assert_output_has "did not report Accepted and ResolvedRefs at its current generation within 0s" || return 1
  assert_output_has "Accepted is True at observedGeneration 4, but the pool is at generation 5" || return 1
  assert_eq "kinference.buoyant.io/InferencePolicy/sensitive-local" "$(cat "$DEMO/.state/detached-policy")"
}

@test "policy_detach refuses when no policy is attached, changing nothing" {
  record namespace/kpg "$POOL_ENTRY"
  pool_ref -
  pol "policy_detach ctx-a"
  assert_status 1 || return 1
  assert_output_has "no policy is attached, so there is nothing to detach" || return 1
  assert_output_has "policy-detach changed nothing" || return 1
  refute_log " patch " || return 1
  refute_file "$DEMO/.state/detached-policy"
}

@test "policy_detach refuses a pool install did not create, changing nothing" {
  pool_ref sensitive-local
  pol "policy_detach ctx-a"
  assert_status 1 || return 1
  assert_output_has "policy-detach changes only the pool install created" || return 1
  assert_output_has "$POOL_ENTRY" || return 1
  refute_log " patch " || return 1
  refute_file "$DEMO/.state/detached-policy"
}

@test "policy_detach dies when the pool still has a policyRef after the patch" {
  record namespace/kpg "$POOL_ENTRY"
  pool_ref sensitive-local
  pol "policy_detach ctx-a"
  assert_status 1 || return 1
  assert_output_has "still has spec.policyRef" || return 1
}

@test "policy_detach dies, recording nothing, when the patch fails" {
  record namespace/kpg "$POOL_ENTRY"
  pool_ref sensitive-local
  reply_rc kubectl "$DETACH_KEY" 1
  pol "policy_detach ctx-a"
  assert_status 1 || return 1
  assert_output_has "cannot remove spec.policyRef from pool inference-pool" || return 1
  refute_file "$DEMO/.state/detached-policy"
}
