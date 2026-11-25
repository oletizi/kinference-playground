load policy_helpers

# Every assertion stands on its own line and uses a failing helper (see
# test/helpers.bash): under bash 3.2 a mid-test [[ ]] cannot fail a test.

setup() {
  own_setup
  setup_policy
}

# ready <resource> <name> <condition>...: the object reports these conditions True.
ready() {
  local res="$1" name="$2" conds
  shift 2
  conds="$(printf '%s\n' "$@" | jq -R . | jq -s 'map({type: ., status: "True"})')"
  reply kubectl "get $res $name -n kpg --ignore-not-found -o json" \
    "$(jq -n --arg n "$name" --argjson c "$conds" '{metadata: {name: $n}, status: {conditions: $c}}')"
}

@test "status prints provider, context, recorded objects, readiness and the policy in effect" {
  record namespace/kpg "$POOL_RES/kpg/inference-pool" "$POLICY_RES/kpg/sensitive-local"
  ready "$IWS_RES" copy-a Ready
  ready "$IWS_RES" copy-b Ready
  ready "$POOL_RES" inference-pool Accepted ResolvedRefs
  applied sensitive-local
  policy_obj sensitive-local 2 2 True
  pool_ref sensitive-local
  pol "status_print ctx-a"
  assert_status 0
  assert_output_has "provider: existing"
  assert_output_has "context: ctx-a"
  assert_output_has "  $POOL_RES/kpg/inference-pool"
  assert_output_has "  $POLICY_RES/kpg/sensitive-local"
  assert_output_has "worker set copy-a: Ready=True"
  assert_output_has "worker set copy-b: Ready=True"
  assert_output_has "pool inference-pool: Accepted=True ResolvedRefs=True"
  assert_output_has "attached=yes"
  assert_output_has "adopted=yes"
  no_mutating_calls
}

@test "status reports missing objects and no applied policy without changing anything" {
  pol "status_print ctx-a"
  assert_status 0
  assert_output_has "nothing recorded"
  assert_output_has "worker set copy-a: not found"
  assert_output_has "pool inference-pool: not found"
  assert_output_has "policy: none applied by the playground"
  no_mutating_calls
}

@test "status shows a condition that is not True" {
  record namespace/kpg
  reply kubectl "get $IWS_RES copy-a -n kpg --ignore-not-found -o json" \
    '{"metadata":{"name":"copy-a"},"status":{"conditions":[{"type":"Ready","status":"False"}]}}'
  pol "status_print ctx-a"
  assert_status 0
  assert_output_has "worker set copy-a: Ready=False"
  assert_output_has "worker set copy-b: not found"
}
