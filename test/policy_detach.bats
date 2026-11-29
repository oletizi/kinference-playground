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

# no_ref_after: the pool's second read (after the patch) has no policyRef.
no_ref_after() {
  reply_nth 2 kubectl "$POOL_GET" '{"metadata":{"name":"inference-pool"},"spec":{}}'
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
