load policy_helpers

# Every assertion stands on its own line and uses a failing helper (see
# test/helpers.bash): under bash 3.2 a mid-test [[ ]] cannot fail a test.

setup() {
  own_setup
  setup_policy
}

ALONE="check -n kpg $LISTING"
ALONE_JSON="check -n kpg -o json $LISTING"
OBJS_GET="get $POOL_RES,$IWS_RES,inferenceproviders.kinference.buoyant.io,referencegrants.gateway.networking.k8s.io -A -o yaml"

with_pool() { printf 'check -n kpg --pool kpg/inference-pool %s %s' "$POOL_OBJECTS" "$*"; }

# check_passes: kinfctl passes the listing alone and with the pool.
check_passes() {
  parses_as "$LISTING" InferencePolicy sensitive-local
  reply kinfctl "$ALONE" "$LISTING: kpg/sensitive-local: ok"
  reply kinfctl "$ALONE_JSON" "$(checked_json kpg/sensitive-local)"
  reply kubectl "$OBJS_GET" "kind: List"
  reply kinfctl "$(with_pool "$LISTING")" "$LISTING: kpg/sensitive-local: ok"
  reply kinfctl "$(with_pool -o json "$LISTING")" "$(checked_json kpg/sensitive-local)"
}

@test "print-listing prints the listing's spec.rules exactly as the article fixture" {
  run "$REPO_ROOT/scripts/print-listing.sh" "$REPO_ROOT/demos/routing-policy/policies/listing-1.yaml"
  assert_status 0
  printf '%s\n' "$output" > "$WORK/printed.txt"
  cmp "$WORK/printed.txt" "$REPO_ROOT/test/fixtures/listing-1.txt"
}

@test "print-listing fails on a file with no spec.rules block" {
  printf 'kind: ConfigMap\n' > "$WORK/cm.yaml"
  run "$REPO_ROOT/scripts/print-listing.sh" "$WORK/cm.yaml"
  assert_status 1
  assert_output_has "no spec.rules block"
}

@test "policy_check passes kinfctl's output and exit status through unchanged" {
  check_passes
  reply kinfctl "$ALONE" "$(printf 'Note: Skipping name checks.\n%s: kpg/sensitive-local\nE   spec.rules[0]: SomeCode: verbatim text' "$LISTING")"
  reply_rc kinfctl "$ALONE" 1
  pol "policy_check $LISTING"
  assert_status 1
  assert_eq "$(printf 'Note: Skipping name checks.\n%s: kpg/sensitive-local\nE   spec.rules[0]: SomeCode: verbatim text' "$LISTING")" "$output"
}

@test "policy_check passes kinfctl's exit status 2 through" {
  check_passes
  reply_rc kinfctl "$ALONE" 2
  pol "policy_check $LISTING"
  assert_status 2
}

@test "policy_check succeeds when kinfctl checked the file's policy" {
  check_passes
  pol "policy_check $LISTING"
  assert_status 0
  assert_eq "$LISTING: kpg/sensitive-local: ok" "$output"
}

@test "policy_check with a context checks against the pool objects from the cluster" {
  check_passes
  pol "policy_check $LISTING ctx-a"
  assert_status 0
  assert_log "^kubectl --context ctx-a $OBJS_GET\$"
  assert_eq "kind: List" "$(cat "$POOL_OBJECTS")"
  assert_log "^kinfctl check -n kpg --pool kpg/inference-pool "
}

@test "a rules fragment with no InferencePolicy fails even when kinfctl exits 0" {
  printf 'rules:\n  - name: r\n' > "$DEMO/fragment.yaml"
  reply_rc kubectl "annotate --local -f fragment.yaml -o json kinference-playground-parse-" 1
  reply kinfctl "check -n kpg fragment.yaml" ""
  reply kinfctl "check -n kpg -o json fragment.yaml" '{"ok": true, "policies": []}'
  pol "policy_check fragment.yaml"
  assert_status 3
  assert_output_has "no InferencePolicy was checked"
}

@test "kinfctl exiting 0 without naming the file's policy fails" {
  check_passes
  reply kinfctl "$ALONE_JSON" "$(checked_json kpg/some-other-policy)"
  pol "policy_check $LISTING"
  assert_status 3
  assert_output_has "no InferencePolicy was checked"
  assert_output_has "kpg/sensitive-local"
}

@test "policy_check names a missing kinfctl" {
  rm "$DEMO/.state/bin/kinfctl"
  pol "policy_check $LISTING"
  assert_status 3
  assert_output_has "kinfctl not found at $DEMO/.state/bin/kinfctl"
}

@test "policy_check: a missing policy file is its own error, exit 3" {
  pol "policy_check policies/no-such-file.yaml"
  assert_status 3
  assert_output_has "[error] policy file not found: policies/no-such-file.yaml"
  refute_log '^kinfctl'
}

@test "policy_check: a failed pool fetch is its own error, exit 3, before kinfctl runs" {
  check_passes
  reply_rc kubectl "$OBJS_GET" 1
  pol "policy_check $LISTING ctx-a"
  assert_status 3
  assert_output_has "cannot read the pool and its destinations from the cluster (context ctx-a)"
  refute_log '^kinfctl'
}

@test "policy_check: a kinfctl exit other than 0, 1 or 2 is its own error, exit 3" {
  check_passes
  reply_rc kinfctl "$ALONE" 101
  pol "policy_check $LISTING"
  assert_status 3
  assert_output_has "kinfctl exited 101"
}

@test "policy_check: its own error exits the shell, so a caller goes on only from a subshell" {
  pol "( policy_check policies/no-such-file.yaml ) || echo caller-saw=\$?"
  assert_status 0
  assert_output_has "caller-saw=3"
}

@test "a file with two InferencePolicies ends with that reason, not 'no InferencePolicy was checked'" {
  check_passes
  reply kubectl "$PARSE_KEY" '{"kind":"InferencePolicy","metadata":{"name":"a"}}
{"kind":"InferencePolicy","metadata":{"name":"b"}}'
  pol "policy_check $LISTING"
  assert_status 3
  assert_output_has "[error] $LISTING holds 2 InferencePolicy objects; the playground checks and applies one policy per file"
  assert_output_lacks "no InferencePolicy was checked"
}

@test "policy_in_effect: by default reports the policy the pool references, attached and adopted" {
  policy_obj sensitive-local 3 3 True
  pool_ref sensitive-local
  pol "policy_in_effect ctx-a"
  assert_status 0
  assert_eq "$(printf 'name=sensitive-local\nfound=yes\nspec_sha256=bbbb\nattached=yes\nadopted=yes')" "$output"
}

@test "policy_in_effect: a named policy the pool's policyRef does not name is attached=no and adopted=no" {
  policy_obj sensitive-local 3 3 True -
  pool_ref some-other-policy
  pol "policy_in_effect ctx-a sensitive-local"
  assert_status 0
  assert_output_has "attached=no"
  assert_output_has "adopted=no"
}

@test "policy_in_effect: Accepted at the current generation is not adopted unless referencedBy lists the pool" {
  policy_obj sensitive-local 3 3 True other-pool
  pool_ref sensitive-local
  pol "policy_in_effect ctx-a sensitive-local"
  assert_status 0
  assert_output_has "attached=yes"
  assert_output_has "adopted=no"
}

@test "policy_in_effect: a policyRef in another API group is attached=no" {
  policy_obj sensitive-local 3 3 True
  pool_ref sensitive-local other.example.io
  pol "policy_in_effect ctx-a sensitive-local"
  assert_status 0
  assert_output_has "attached=no"
}

@test "policy_in_effect: observed generation behind, so adopted=no" {
  policy_obj sensitive-local 4 3 True
  pool_ref sensitive-local
  pol "policy_in_effect ctx-a"
  assert_status 0
  assert_output_has "attached=yes"
  assert_output_has "adopted=no"
}

@test "policy_in_effect: Accepted False, so adopted=no" {
  policy_obj sensitive-local 3 3 False
  pool_ref sensitive-local
  pol "policy_in_effect ctx-a"
  assert_status 0
  assert_output_has "adopted=no"
}

@test "policy_in_effect: no name and no policyRef reports none" {
  pool_ref -
  pol "policy_in_effect ctx-a"
  assert_status 0
  assert_eq "$(printf 'name=none\nattached=no\nadopted=no')" "$output"
}

@test "policy_in_effect: a policy missing from the cluster is found=no, not an error" {
  pool_ref -
  pol "policy_in_effect ctx-a sensitive-local"
  assert_status 0
  assert_output_has "found=no"
  assert_output_has "adopted=no"
}


@test "policy_apply checks, applies, records, attaches with its own field manager, and waits" {
  check_passes
  reply kubectl "apply -n kpg -f $LISTING -o name" "inferencepolicy.kinference.buoyant.io/sensitive-local"
  reply_nth 1 kubectl "get $POLICY_RES sensitive-local $POLICY_GET_SUFFIX" \
    '{"metadata":{"generation":1},"spec":{},"status":{}}'
  policy_obj sensitive-local 1 1 True
  pool_ref sensitive-local
  pol "policy_apply ctx-a $LISTING"
  assert_status 0
  assert_output_has "in effect"
  assert_output_has "inferencepolicies.kinference.buoyant.io/kpg/sensitive-local"
  assert_eq "sensitive-local" "$(cat "$DEMO/.state/applied-policy")"
  local created recorded patched
  created="$(grep -n -E '^kubectl --context ctx-a apply -n kpg -f ' "$STUB_CALL_LOG" | cut -d: -f1)"
  recorded="$(grep -n -E '^kubectl --context ctx-a apply -f -$' "$STUB_CALL_LOG" | cut -d: -f1)"
  patched="$(grep -n -E "^kubectl --context ctx-a patch $POOL_RES inference-pool -n kpg --type merge --field-manager=kinference-playground-policy " "$STUB_CALL_LOG" | cut -d: -f1)"
  [ -n "$created" ]
  [ -n "$recorded" ]
  [ -n "$patched" ]
  [ "$created" -lt "$recorded" ]
  [ "$recorded" -lt "$patched" ]
  assert_log '"policyRef":\{"group":"kinference.buoyant.io","kind":"InferencePolicy","name":"sensitive-local"\}'
}

@test "policy_apply applies nothing when the check fails" {
  check_passes
  reply_rc kinfctl "$(with_pool "$LISTING")" 1
  pol "policy_apply ctx-a $LISTING"
  assert_status 1
  assert_output_has "not applying"
  no_mutating_calls_but_parse
}

@test "policy_apply dies naming the policy when it is not in effect in time" {
  check_passes
  reply kubectl "apply -n kpg -f $LISTING -o name" "inferencepolicy.kinference.buoyant.io/sensitive-local"
  policy_obj sensitive-local 2 1 True
  pool_ref sensitive-local
  pol "POLICY_WAIT_SECONDS=0 policy_apply ctx-a $LISTING"
  assert_status 1
  assert_output_has "sensitive-local was not in effect"
  assert_output_has "adopted=no"
}

@test "policy_apply refuses a file holding more than the InferencePolicy" {
  check_passes
  reply kubectl "$PARSE_KEY" '{"kind":"InferencePolicy","metadata":{"name":"sensitive-local"}}
{"kind":"ConfigMap","metadata":{"name":"x"}}'
  pol "policy_apply ctx-a $LISTING"
  assert_status 1
  assert_output_has "must hold exactly one object, an InferencePolicy"
}

# no_mutating_calls_but_parse: nothing changed the cluster (the offline
# annotate --local parse is not a change).
no_mutating_calls_but_parse() {
  grep -v -e ' annotate --local ' "$STUB_CALL_LOG" > "$WORK/calls.cluster" || true
  if grep -E -- "$MUTATING" "$WORK/calls.cluster"; then
    echo "unexpected cluster change(s) above" >&2
    return 1
  fi
}
