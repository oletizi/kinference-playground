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

@test "status prints provider, context, recorded objects, readiness and the policy the pool references" {
  record namespace/kpg "$POOL_RES/kpg/inference-pool" "$POLICY_RES/kpg/sensitive-local"
  ready "$IWS_RES" copy-a Ready
  ready "$IWS_RES" copy-b Ready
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
  assert_output_has "policy (the pool's policyRef): sensitive-local"
  assert_output_has "  attached=yes"
  assert_output_has "  adopted=yes"
  assert_output_lacks "last applied from this checkout"
  no_mutating_calls
}

@test "status reports missing objects and no policy without changing anything" {
  pol "status_print ctx-a"
  assert_status 0
  assert_output_has "nothing recorded"
  assert_output_has "worker set copy-a: not found"
  assert_output_has "pool inference-pool: not found"
  assert_output_has "policy: unknown (pool inference-pool not found)"
  no_mutating_calls
}

@test "status after uninstall and install with a stale applied-policy hint exits 0 with a not-found line" {
  record namespace/kpg "$POOL_RES/kpg/inference-pool"
  applied sensitive-local
  pool_ref -
  pol "status_print ctx-a"
  assert_status 0
  assert_output_has "policy (the pool's policyRef): none"
  assert_output_has "last applied from this checkout: sensitive-local (not the policy the pool references)"
  assert_output_has "  sensitive-local: not found (re-run policy-apply)"
  no_mutating_calls
}

@test "status names a policy someone else attached, and the different one this checkout applied" {
  record namespace/kpg
  applied sensitive-local
  policy_obj hand-made 1 1 True
  policy_obj sensitive-local 1 1 True -
  pool_ref hand-made
  pol "status_print ctx-a"
  assert_status 0
  assert_output_has "policy (the pool's policyRef): hand-made"
  assert_output_has "  name=hand-made"
  assert_output_has "last applied from this checkout: sensitive-local (not the policy the pool references)"
  assert_output_has "  name=sensitive-local"
  no_mutating_calls
}

@test "status names a policyRef attached with no applied-policy hint" {
  record namespace/kpg
  policy_obj hand-made 1 1 True
  pool_ref hand-made
  pol "status_print ctx-a"
  assert_status 0
  assert_output_has "policy (the pool's policyRef): hand-made"
  assert_output_has "  attached=yes"
  assert_output_has "  adopted=yes"
}

@test "status shows a policyRef in another API group as such" {
  record namespace/kpg
  pool_ref sensitive-local other.example.io
  pol "status_print ctx-a"
  assert_status 0
  assert_output_has "policy (the pool's policyRef): other.example.io/InferencePolicy/sensitive-local, which is not a kinference.buoyant.io InferencePolicy"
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

# After uninstall the Kinference CRDs are gone, so kubectl cannot get the
# worker sets or the pool at all (it exits 1: no such resource type).
@test "status after uninstall, with the Kinference CRDs gone, says so and exits 0" {
  reply_rc kubectl "get $IWS_RES copy-a -n kpg --ignore-not-found -o json" 1
  reply_rc kubectl "get $IWS_RES copy-b -n kpg --ignore-not-found -o json" 1
  reply_rc kubectl "get $POOL_RES inference-pool -n kpg --ignore-not-found -o json" 1
  applied sensitive-local
  pol "status_print ctx-a"
  assert_status 0 || return 1
  assert_output_has "nothing recorded" || return 1
  assert_output_has "worker set copy-a: not installed (no $IWS_RES in the cluster)" || return 1
  assert_output_has "pool inference-pool: not installed (no $POOL_RES in the cluster)" || return 1
  assert_output_has "policy: unknown (no $POOL_RES in the cluster)" || return 1
  no_mutating_calls
}

@test "status still fails when a worker set cannot be read although its CRD exists" {
  reply_rc kubectl "get $IWS_RES copy-a -n kpg --ignore-not-found -o json" 1
  reply kubectl "get crd $IWS_RES --ignore-not-found -o name" "customresourcedefinition.apiextensions.k8s.io/$IWS_RES"
  pol "status_print ctx-a"
  assert_status 1 || return 1
  assert_output_has "cannot read $IWS_RES/copy-a"
}

@test "status fails when the CRD lookup itself fails after a failed get" {
  reply_rc kubectl "get $IWS_RES copy-a -n kpg --ignore-not-found -o json" 1
  reply_rc kubectl "get crd $IWS_RES --ignore-not-found -o name" 1
  pol "status_print ctx-a"
  assert_status 1 || return 1
  assert_output_has "cannot read $IWS_RES/copy-a" || return 1
  assert_output_lacks "not installed"
}

@test "status still fails when the pool cannot be read for the policy although its CRD exists" {
  pool_ref sensitive-local
  reply_nth_rc 2 kubectl "get $POOL_RES inference-pool -n kpg --ignore-not-found -o json" 1
  reply kubectl "get crd $POOL_RES --ignore-not-found -o name" "customresourcedefinition.apiextensions.k8s.io/$POOL_RES"
  pol "status_print ctx-a"
  assert_status 1 || return 1
  assert_output_has "pool inference-pool: Accepted=True" || return 1
  assert_output_has "cannot read pool inference-pool"
}

@test "status holds back kubectl's error when the type is not installed, and prints it when it stops" {
  reply_rc kubectl "get $IWS_RES copy-a -n kpg --ignore-not-found -o json" 1
  reply_err kubectl "get $IWS_RES copy-a -n kpg --ignore-not-found -o json" "error: the server doesn't have a resource type"
  reply_rc kubectl "get $IWS_RES copy-b -n kpg --ignore-not-found -o json" 1
  reply_rc kubectl "get $POOL_RES inference-pool -n kpg --ignore-not-found -o json" 1
  pol "status_print ctx-a"
  assert_status 0 || return 1
  assert_output_lacks "doesn't have a resource type" || return 1
  reply kubectl "get crd $IWS_RES --ignore-not-found -o name" "customresourcedefinition.apiextensions.k8s.io/$IWS_RES"
  pol "status_print ctx-a"
  assert_status 1 || return 1
  assert_output_has "doesn't have a resource type"
}

@test "status notes an unfinished uninstall: objects recorded, Kinference CRDs gone" {
  record namespace/kpg helmrelease/kpg/kinference
  reply_rc kubectl "get $IWS_RES copy-a -n kpg --ignore-not-found -o json" 1
  reply_rc kubectl "get $IWS_RES copy-b -n kpg --ignore-not-found -o json" 1
  reply_rc kubectl "get $POOL_RES inference-pool -n kpg --ignore-not-found -o json" 1
  pol "status_print ctx-a"
  assert_status 0 || return 1
  assert_output_has "an uninstall did not finish; run: just demo routing-policy uninstall"
}

@test "status after a clean uninstall has no unfinished-uninstall note" {
  reply_rc kubectl "get $IWS_RES copy-a -n kpg --ignore-not-found -o json" 1
  reply_rc kubectl "get $IWS_RES copy-b -n kpg --ignore-not-found -o json" 1
  reply_rc kubectl "get $POOL_RES inference-pool -n kpg --ignore-not-found -o json" 1
  pol "status_print ctx-a"
  assert_status 0 || return 1
  assert_output_lacks "did not finish"
}
