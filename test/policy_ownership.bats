load policy_helpers
load ownership_cleanup_helpers

# policy-apply follows install's rule: it never adopts an object it did not
# create. An InferencePolicy of the file's name that already exists must be one
# the playground recorded, with the uid it recorded; otherwise policy-apply
# changes nothing. uninstall deletes a recorded object only while its uid
# matches the recorded one.
#
# Every assertion uses a failing helper or `|| return 1` (see test/helpers.bash).

setup() {
  own_setup
  setup_policy
}

@test "policy_apply refuses an existing InferencePolicy the playground did not record" {
  check_passes
  record namespace/kpg "$POOL_ENTRY"
  live_uid foreign-1
  applies_as foreign-1
  in_effect
  pol "policy_apply ctx-a $LISTING"
  assert_status 1 || return 1
  assert_output_has "$POLICY_ENTRY already exists and the playground did not create it" || return 1
  assert_output_has "kubectl --context ctx-a -n kpg delete $POLICY_RES sensitive-local" || return 1
  assert_output_has "metadata.name in $LISTING" || return 1
  no_mutating_calls_but_parse
}

@test "policy_apply refuses a recorded policy that was deleted and created again" {
  check_passes
  record_uids "$POLICY_ENTRY pol1" namespace/kpg "$POOL_ENTRY" "$POLICY_ENTRY"
  live_uid pol2
  applies_as pol2
  in_effect
  pol "policy_apply ctx-a $LISTING"
  assert_status 1 || return 1
  assert_output_has "$POLICY_ENTRY is not the object the playground created" || return 1
  assert_output_has "its uid is pol2" || return 1
  assert_output_has "recorded pol1" || return 1
  no_mutating_calls_but_parse
}

@test "policy_apply refuses a recorded policy with no recorded uid" {
  check_passes
  record namespace/kpg "$POOL_ENTRY" "$POLICY_ENTRY"
  live_uid pol1
  applies_as pol1
  in_effect
  pol "policy_apply ctx-a $LISTING"
  assert_status 1 || return 1
  assert_output_has "$POLICY_ENTRY is not the object the playground created" || return 1
  assert_output_has "recorded none" || return 1
  no_mutating_calls_but_parse
}

@test "policy_apply re-applies its own recorded policy" {
  check_passes
  record_uids "$POLICY_ENTRY pol1" namespace/kpg "$POOL_ENTRY" "$POLICY_ENTRY"
  live_uid pol1
  applies_as pol1
  in_effect
  pol "policy_apply ctx-a $LISTING"
  assert_status 0 || return 1
  assert_log "^kubectl --context ctx-a $APPLY_KEY\$" || return 1
  assert_output_has "in effect"
}

@test "policy_apply dies if the object kubectl applied has a different uid than the one checked" {
  check_passes
  record_uids "$POLICY_ENTRY pol1" namespace/kpg "$POOL_ENTRY" "$POLICY_ENTRY"
  live_uid pol1
  applies_as pol9
  in_effect
  pol "policy_apply ctx-a $LISTING"
  assert_status 1 || return 1
  assert_output_has "uid pol9" || return 1
  refute_log "patch $POOL_RES"
}

# The reader's own flow: policy-apply creates the policy, policy-apply again
# re-applies it, and uninstall deletes it.
@test "reader flow: policy-apply, policy-apply again, then uninstall deletes the policy" {
  check_passes
  record namespace/kpg "$POOL_ENTRY"
  creates_as pol1
  applies_as pol1
  in_effect
  pol "policy_apply ctx-a $LISTING"
  assert_status 0 || return 1
  assert_eq 1 "$(grep -c -F -- "kubectl --context ctx-a $CREATE_KEY" "$STUB_CALL_LOG")" || return 1
  record_from_last_write || return 1
  live_uid pol1
  pol "policy_apply ctx-a $LISTING"
  assert_status 0 || return 1
  assert_eq 1 "$(grep -c -F -- "kubectl --context ctx-a $CREATE_KEY" "$STUB_CALL_LOG")" || return 1
  assert_eq 1 "$(grep -c -F -- "kubectl --context ctx-a $APPLY_KEY" "$STUB_CALL_LOG")" || return 1
  record_from_last_write || return 1
  empty_namespace kpg
  reply kubectl "api-resources --namespaced --verbs=list -o name" "$(printf '%s\n' "${TYPES[@]}" "$IPOL")"
  objects kpg "$IPOL" '[{"metadata":{"name":"sensitive-local","uid":"pol1"}}]'
  crd_present "$IPOL" '[{"metadata":{"name":"sensitive-local","namespace":"kpg","uid":"pol1"}}]'
  pol 'own_cleanup ctx-a'
  assert_status 0 || return 1
  assert_log "delete $IPOL sensitive-local -n kpg" || return 1
  assert_log 'delete namespace kpg'
}

@test "uninstall refuses a recorded policy whose live uid is not the recorded one" {
  record_uids "$POLICY_ENTRY pol1" namespace/kpg "$POLICY_ENTRY"
  empty_namespace kpg
  reply kubectl "api-resources --namespaced --verbs=list -o name" "$(printf '%s\n' "${TYPES[@]}" "$IPOL")"
  objects kpg "$IPOL" '[{"metadata":{"name":"sensitive-local","uid":"pol2"}}]'
  crd_present "$IPOL" '[{"metadata":{"name":"sensitive-local","namespace":"kpg","uid":"pol2"}}]'
  pol 'own_cleanup ctx-a'
  assert_status 1 || return 1
  assert_output_has "crd/$IPOL: has custom resource $POLICY_ENTRY" || return 1
  assert_output_has "namespace/kpg: holds $IPOL/sensitive-local" || return 1
  refute_log 'delete|uninstall'
}

# A policy created by someone else between the check and the create: create
# fails on the existing name, and the reader gets the same refusal.
@test "policy_apply refuses a policy that appears between the check and the create" {
  check_passes
  record namespace/kpg "$POOL_ENTRY"
  reply_nth 2 kubectl "$LIVE_UID_GET" foreign-1
  reply_err kubectl "$CREATE_KEY" 'Error from server (AlreadyExists): inferencepolicies.kinference.buoyant.io "sensitive-local" already exists'
  reply_rc kubectl "$CREATE_KEY" 1
  in_effect
  pol "policy_apply ctx-a $LISTING"
  assert_status 1 || return 1
  assert_output_has "$POLICY_ENTRY already exists and the playground did not create it" || return 1
  refute_log "apply -n kpg -f $LISTING" || return 1
  refute_log 'apply -f -$' || return 1
  refute_log "patch $POOL_RES"
}

@test "policy_apply reports a failed create when no policy appeared" {
  check_passes
  record namespace/kpg "$POOL_ENTRY"
  reply_rc kubectl "$CREATE_KEY" 1
  in_effect
  pol "policy_apply ctx-a $LISTING"
  assert_status 1 || return 1
  assert_output_has "kubectl create of $LISTING failed" || return 1
  refute_log 'apply -f -$'
}

@test "uninstall refuses a policy entry recorded without a uid and says what to do" {
  record namespace/kpg "$POLICY_ENTRY"
  empty_namespace kpg
  reply kubectl "api-resources --namespaced --verbs=list -o name" "$(printf '%s\n' "${TYPES[@]}" "$IPOL")"
  objects kpg "$IPOL" '[{"metadata":{"name":"sensitive-local","uid":"pol1"}}]'
  crd_present "$IPOL" '[{"metadata":{"name":"sensitive-local","namespace":"kpg","uid":"pol1"}}]'
  pol 'own_cleanup ctx-a'
  assert_status 1 || return 1
  assert_output_has "$POLICY_ENTRY, which is recorded without a uid" || return 1
  assert_output_has "kubectl --context ctx-a -n kpg delete $IPOL sensitive-local" || return 1
  assert_output_has "namespace/kpg: holds $IPOL/sensitive-local" || return 1
  refute_log 'delete|uninstall'
}
