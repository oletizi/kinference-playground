load helpers

# Every assertion stands on its own line and uses a failing helper (see
# test/helpers.bash): under bash 3.2 a mid-test [[ ]] cannot fail a test.

TRACES="$REPO_ROOT/test/fixtures/traces"

# fnd <shell>: run with lib/findings.sh loaded.
fnd() {
  run bash -c "source '$REPO_ROOT/lib/common.sh'; source '$REPO_ROOT/lib/findings.sh'; $1"
}

# trace <name>: the send line recorded in test/fixtures/traces/send-<name>.json.
trace() { cat "$TRACES/send-$1.json"; }

classify() {
  fnd "classify_cache_finding '$(trace "$1")' '$(trace "$2")' $3 $4"
}

@test "an always-pick-A trace is never demonstrated" {
  classify copy-a copy-a yes verified
  assert_status 0
  assert_eq not-demonstrated "$output"
}

@test "A then B, membership unchanged, preconditions verified: demonstrated" {
  classify copy-a copy-b yes verified
  assert_status 0
  assert_eq demonstrated "$output"
}

@test "membership changed between the steps: inconclusive" {
  classify copy-a copy-b no verified
  assert_eq inconclusive "$output"
}

@test "a warm or reset not verified: inconclusive" {
  classify copy-a copy-b yes unverified
  assert_eq inconclusive "$output"
}

@test "a destination without evidence: inconclusive, in either step" {
  classify unknown copy-b yes verified
  assert_eq inconclusive "$output"
  classify copy-a unknown yes verified
  assert_eq inconclusive "$output"
}

@test "the cache advantage followed backwards, or a refusal: not demonstrated" {
  classify copy-b copy-a yes verified
  assert_eq not-demonstrated "$output"
  classify copy-a refused yes verified
  assert_eq not-demonstrated "$output"
  classify copy-a provider yes verified
  assert_eq not-demonstrated "$output"
}

@test "classify_cache_finding stops on arguments it does not know" {
  classify copy-a copy-b maybe verified
  assert_status 1
  assert_output_has "membership-unchanged must be yes or no"
  classify copy-a copy-b yes sure
  assert_status 1
  assert_output_has "preconditions must be verified or unverified"
  fnd "classify_cache_finding 'not json' '$(trace copy-b)' yes verified"
  assert_status 1
  assert_output_has "not a send result"
}

@test "check_result: a queue that changed or timed out around the probe is inconclusive" {
  fnd "check_result copy-b '$(trace copy-b)' changed"
  assert_status 0
  assert_eq inconclusive "$output"
  fnd "check_result copy-b '$(trace copy-b)' timeout"
  assert_eq inconclusive "$output"
}

@test "check_result: settled, the expected destination passes and another fails" {
  fnd "check_result copy-b '$(trace copy-b)' settled"
  assert_eq pass "$output"
  fnd "check_result copy-b '$(trace copy-a)' settled"
  assert_eq fail "$output"
  fnd "check_result local '$(trace copy-a)' none"
  assert_eq pass "$output"
  fnd "check_result local '$(trace provider)' none"
  assert_eq fail "$output"
  fnd "check_result local '$(trace refused)' none"
  assert_eq fail "$output"
}

@test "check_result: a destination without evidence is inconclusive, never a pass" {
  fnd "check_result copy-b '$(trace unknown)' settled"
  assert_eq inconclusive "$output"
  fnd "check_result local '$(trace unknown)' none"
  assert_eq inconclusive "$output"
}

@test "check_result: a refusal passes only when it names the expected rule" {
  fnd "check_result refused:sensitive-workloads-stay-local '$(trace refused)' settled"
  assert_eq pass "$output"
  fnd "check_result refused:another-rule '$(trace refused)' settled"
  assert_eq fail "$output"
  fnd "check_result refused:sensitive-workloads-stay-local '$(trace copy-a)' settled"
  assert_eq fail "$output"
}

@test "check_result: a 403 whose body named no rule is inconclusive, not a policy failure" {
  fnd "check_result refused:sensitive-workloads-stay-local '$(trace refused-unparsed)' settled"
  assert_status 0
  assert_eq inconclusive "$output"
}

@test "check_result stops on an expectation or settle state it does not know" {
  fnd "check_result somewhere '$(trace copy-a)' settled"
  assert_status 1
  assert_output_has "expectation 'somewhere'"
  fnd "check_result copy-a '$(trace copy-a)' calm"
  assert_status 1
  assert_output_has "settle state 'calm'"
}
