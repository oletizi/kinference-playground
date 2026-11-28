load policy_helpers

# policy-apply attaches the policy only to the pool install created. The
# namespace and the pool must both be in the ownership record before
# policy-apply creates the policy, writes the record or patches the pool; on
# a cluster where someone else made a pool named inference-pool, it changes
# nothing and tells the reader to run install.
#
# Every assertion uses a failing helper or `|| return 1` (see test/helpers.bash).

setup() {
  own_setup
  setup_policy
}

# refuses_untouched: policy-apply changed nothing in the cluster: no create,
# no apply, no record write, no patch.
refuses_untouched() {
  no_mutating_calls_but_parse || return 1
  refute_log "$CREATE_KEY" || return 1
  refute_log 'apply -f -$' || return 1
  refute_log "patch $POOL_RES" || return 1
  refute_file "$DEMO/.state/applied-policy"
}

@test "policy_apply refuses an existing cluster's unrecorded inference-pool, changing nothing" {
  check_passes
  pool_ref -
  creates_as pol1
  in_effect
  pol "policy_apply ctx-a $LISTING"
  assert_status 1 || return 1
  assert_output_has "policy-apply attaches only to the pool install created" || return 1
  assert_output_has "namespace/kpg" || return 1
  assert_output_has "$POOL_ENTRY" || return 1
  assert_output_has "just demo routing-policy install" || return 1
  refuses_untouched
}

@test "policy_apply refuses when the namespace is recorded but the pool is not" {
  check_passes
  record namespace/kpg
  creates_as pol1
  in_effect
  pol "policy_apply ctx-a $LISTING"
  assert_status 1 || return 1
  assert_output_has "not in the playground's ownership record: $POOL_ENTRY" || return 1
  assert_output_lacks "record: namespace/kpg" || return 1
  refuses_untouched
}

@test "policy_apply refuses when the pool is recorded but the namespace is not" {
  check_passes
  record "$POOL_ENTRY"
  creates_as pol1
  in_effect
  pol "policy_apply ctx-a $LISTING"
  assert_status 1 || return 1
  assert_output_has "not in the playground's ownership record: namespace/kpg" || return 1
  refuses_untouched
}

@test "policy_apply checks the record before running kinfctl against the cluster's pool" {
  check_passes
  pol "policy_apply ctx-a $LISTING"
  assert_status 1 || return 1
  refute_log "$OBJS_GET" || return 1
  refuses_untouched
}

@test "policy_apply goes ahead when install recorded the namespace and the pool" {
  check_passes
  record namespace/kpg "$POOL_ENTRY"
  creates_as pol1
  in_effect
  pol "policy_apply ctx-a $LISTING"
  assert_status 0 || return 1
  assert_log "patch $POOL_RES inference-pool -n kpg" || return 1
  assert_output_has "in effect"
}
