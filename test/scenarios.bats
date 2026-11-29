load scenario_helpers

# The scenario scripts (demos/routing-policy/scenarios) and lib/scenario_run.sh.
# Every assertion stands on its own line and uses a failing helper (see
# test/helpers.bash): under bash 3.2 a mid-test [[ ]] cannot fail a test.

SCRIPTS="$REPO_ROOT/demos/routing-policy/scenarios"
POLICY_RES=inferencepolicies.kinference.buoyant.io
POOL_RES=inferencepools.kinference.buoyant.io
LISTING_PARSE="annotate --local -f policies/example-policy.yaml -o json kinference-playground-parse-"
POOL_OBJECTS=inferencepools.kinference.buoyant.io,inferenceworkersets.kinference.buoyant.io,inferenceproviders.kinference.buoyant.io,referencegrants.gateway.networking.k8s.io
# GW and GW_PORT (the gateway's address and a free local port) come from
# scenario_helpers' setup.

# The example policy's spec as kubectl reads policies/example-policy.yaml, as sorted compact
# JSON: what the live policy holds when the shipped example policy is applied.
EXAMPLE_SPEC="$(cat "$REPO_ROOT/test/fixtures/example-policy.spec.json")"
# The example policy with the queue limit edited from 2 to 5, as section 5 of the
# README once invited.
EDITED_SPEC="$(jq -c '.rules[0].route.exclude[0].drop.queuedPrompts.greaterThan = 5' <<<"$EXAMPLE_SPEC")"

# demo: a scratch demo directory (config.local.env for the existing
# provider, the real pins.env and policies, the kinfctl stub).
demo() {
  DEMO="$WORK/demo"
  mkdir -p "$DEMO/.state/bin"
  ln -s "$REPO_ROOT/demos/routing-policy/policies" "$DEMO/policies"
  ln -s "$REPO_ROOT/base/pins.env" "$DEMO/pins.env"
  printf 'PROVIDER=existing\nKUBE_CONTEXT=ctx-a\nGATEWAY_LOCAL_PORT=%s\nNAMESPACE=kpg\n' "$GW_PORT" > "$DEMO/config.local.env"
  printf '#!/usr/bin/env bash\nexec "%s" "$@"\n' "$REPO_ROOT/test/stubs/kinfctl" > "$DEMO/.state/bin/kinfctl"
  chmod +x "$DEMO/.state/bin/kinfctl"
  mkdir -p "$STUB_FIXTURES/kinfctl"
}

# in_effect <name> <spec-json> [generation observed]: the pool's policyRef
# names <name>, whose spec is <spec-json>, Accepted at <observed> for
# <generation> (default 1 and 1) and referenced by the pool.
in_effect() {
  reply kubectl "get $POOL_RES inference-pool -n kpg -o json" "$(jq -n --arg n "$1" \
    '{spec: {policyRef: {group: "kinference.buoyant.io", kind: "InferencePolicy", name: $n}}}')"
  reply kubectl "get $POLICY_RES $1 -n kpg --ignore-not-found -o json" "$(jq -n --arg n "$1" --argjson s "$2" \
    --argjson g "${3:-1}" --argjson o "${4:-1}" '{metadata: {name: $n, generation: $g}, spec: $s,
      status: {referencedBy: ["inference-pool"], conditions: [{type: "Accepted", status: "True", observedGeneration: $o}]}}')"
}

RESTORE="git checkout -- demos/routing-policy/policies/example-policy.yaml"

# scenario <name>: run the scenario script against the stubs, with every
# wait cut to one read.
scenario() {
  run env PATH="$REPO_ROOT/test/stubs/scenario:/usr/bin:/bin" INSTALL_DEMO_DIR="$DEMO" \
    SCN_IDLE_TIMEOUT=0 SCN_BUSY_SETTLE_TIMEOUT=0 SCN_BELOW_SETTLE_TIMEOUT=0 SCN_PROVIDER_LOG_SECONDS=0 \
    bash "$SCRIPTS/$1.sh" ctx-a
}

# lib <shell>: run with lib/scenario_run.sh and what it builds on loaded.
lib() {
  run env PATH="$REPO_ROOT/test/stubs/scenario:/usr/bin:/bin" bash -c \
    "source '$REPO_ROOT/lib/common.sh'; source '$REPO_ROOT/lib/policy.sh'; source '$REPO_ROOT/lib/scenario.sh'; source '$REPO_ROOT/lib/findings.sh'; source '$REPO_ROOT/lib/scenario_run.sh'; NAMESPACE=kpg; KINFERENCE_VERSION=9.9.9; $1"
}

# kinfctl_says <file> <status> <output>: kinfctl check against the pool.
kinfctl_says() {
  reply kinfctl "check -n kpg --pool kpg/inference-pool $DEMO/.state/pool-objects.yaml $1" "$3"
  reply_rc kinfctl "check -n kpg --pool kpg/inference-pool $DEMO/.state/pool-objects.yaml $1" "$2"
}

UNKNOWN=policies/mistakes/unknown-model.yaml
MISSING=policies/mistakes/missing-local-backend.yaml
W_LINE='W   spec.rules[0].route.consider[0].models.names[0]: UnknownModel: no destination declares it'
E_LINE='E   spec.rules[0].route.exclude[0].drop.queuedPrompts: DropTermWrongClass: pin backend.type to Local'

# The pin: the scenarios' explanations are written for one policy, the
# shipped example policy, identified by a spec hash in lib/scenario_run.sh.
@test "the pinned example-policy spec hash is the hash of the shipped spec fixture" {
  local pinned
  pinned="$(bash -c "source '$REPO_ROOT/lib/common.sh'; source '$REPO_ROOT/lib/policy.sh'; source '$REPO_ROOT/lib/scenario_run.sh'; printf '%s' \"\$SCN_EXAMPLE_SPEC_SHA256\"")" || return 1
  [ -n "$pinned" ] || return 1
  assert_eq "$pinned" "$(jq -cS . "$REPO_ROOT/test/fixtures/example-policy.spec.json" | shasum -a 256 | cut -d' ' -f1)"
}

# kubectl reads YAML offline (annotate --local contacts no cluster); kubectl is
# a prerequisite of every provider.
@test "the shipped spec fixture is the spec of policies/example-policy.yaml as kubectl reads it" {
  local k parsed
  k="$(command -v kubectl)" || { echo "kubectl is needed to read policies/example-policy.yaml" >&2; return 1; }
  parsed="$("$k" annotate --local -f "$REPO_ROOT/demos/routing-policy/policies/example-policy.yaml" -o json kinference-playground-parse- | jq -cS '.spec')" || return 1
  assert_eq "$(jq -cS . "$REPO_ROOT/test/fixtures/example-policy.spec.json")" "$parsed"
}

@test "a scenario stops when another policy is in effect, naming it and how to restore the example policy" {
  demo
  in_effect some-other-policy '{"rules":[{"name":"r"}]}'
  scenario busy-copies
  assert_status 1 || return 1
  assert_output_has "In effect now: some-other-policy" || return 1
  assert_output_has "$RESTORE" || return 1
  assert_output_has "just demo routing-policy policy-apply" || return 1
  assert_output_has "the example policy as shipped (policy sensitive-local, spec sha256 " || return 1
  refute_log "port-forward"
}

@test "a scenario stops when the example policy's name is in effect with a different spec" {
  demo
  in_effect sensitive-local '{"rules":[{"name":"changed-rule"}]}'
  scenario cache-vs-load
  assert_status 1 || return 1
  assert_output_has "In effect now: sensitive-local (spec sha256" || return 1
  assert_output_has "attached=yes, adopted=yes" || return 1
  assert_output_has "$RESTORE" || return 1
  refute_log "port-forward"
}

# The reader edits policies/example-policy.yaml itself and applies it: the file
# and the policy in effect agree, but neither is the shipped example policy, so
# the scenarios' explanations would not describe the policy. They refuse.
@test "a scenario stops when an edited example-policy.yaml was applied, although file and policy agree" {
  demo
  reply kubectl "$LISTING_PARSE" "$(jq -n --argjson s "$EDITED_SPEC" '{kind: "InferencePolicy", metadata: {name: "sensitive-local"}, spec: $s}')"
  in_effect sensitive-local "$EDITED_SPEC"
  scenario busy-copies
  assert_status 1 || return 1
  assert_output_has "In effect now: sensitive-local (spec sha256" || return 1
  assert_output_has "their explanations describe its rules" || return 1
  assert_output_has "$RESTORE" || return 1
  assert_output_lacks "[pass]" || return 1
  refute_log "port-forward"
}

@test "a scenario runs when the shipped example policy is in effect, whatever the file now holds" {
  demo
  reply kubectl "$LISTING_PARSE" "$(jq -n --argjson s "$EDITED_SPEC" '{kind: "InferencePolicy", metadata: {name: "sensitive-local"}, spec: $s}')"
  in_effect sensitive-local "$EXAMPLE_SPEC"
  kinfctl_says "$UNKNOWN" 1 "$W_LINE"
  kinfctl_says "$MISSING" 1 "$E_LINE"
  scenario broken-policy
  assert_status 0 || return 1
  assert_output_has "The example policy (sensitive-local, spec sha256 $(jq -cS . "$REPO_ROOT/test/fixtures/example-policy.spec.json" | shasum -a 256 | cut -d' ' -f1)) is in effect"
}

@test "a scenario stops when the example policy is attached but Kinference has not adopted this version" {
  demo
  in_effect sensitive-local "$EXAMPLE_SPEC" 2 1
  scenario broken-policy
  assert_status 1 || return 1
  assert_output_has "adopted=no" || return 1
  assert_output_has "just demo routing-policy policy-apply" || return 1
  refute_log "^kinfctl"
}

@test "broken-policy: both mistakes flagged with kinfctl's own lines: pass, printed verbatim, exit 0" {
  demo
  in_effect sensitive-local "$EXAMPLE_SPEC"
  kinfctl_says "$UNKNOWN" 1 "$W_LINE"
  kinfctl_says "$MISSING" 1 "$E_LINE"
  scenario broken-policy
  assert_status 0
  assert_output_has "attached=yes adopted=yes"
  assert_output_has "$W_LINE"
  assert_output_has "$E_LINE"
  assert_output_has "required check: broken-policy: kinfctl check flags $UNKNOWN: pass"
  assert_output_has "required check: broken-policy: kinfctl check flags $MISSING: pass"
  assert_output_has "Kinference 0.1.0-alpha.8. The model servers are simulators: every timing here is simulated"
}

@test "broken-policy: kinfctl accepting a mistake fails the check and the scenario exits 1" {
  demo
  in_effect sensitive-local "$EXAMPLE_SPEC"
  kinfctl_says "$UNKNOWN" 1 "$W_LINE"
  kinfctl_says "$MISSING" 0 "$MISSING: kpg/missing-local-backend: ok"
  reply kubectl "annotate --local -f $MISSING -o json kinference-playground-parse-" \
    '{"kind":"InferencePolicy","metadata":{"name":"missing-local-backend"}}'
  reply kinfctl "check -n kpg --pool kpg/inference-pool $DEMO/.state/pool-objects.yaml -o json $MISSING" \
    '{"ok":true,"policies":[{"policy":"kpg/missing-local-backend"}]}'
  scenario broken-policy
  assert_status 1
  assert_output_has "[fail] $MISSING: expected kinfctl to flag it; kinfctl found nothing to fix: it accepted a broken policy"
  assert_output_has "required check: broken-policy: kinfctl check flags $MISSING: fail"
}

@test "broken-policy: a file kinfctl could not check, or findings with no E/W line, is inconclusive, never a pass" {
  demo
  in_effect sensitive-local "$EXAMPLE_SPEC"
  kinfctl_says "$UNKNOWN" 2 "Error: unknown flag"
  kinfctl_says "$MISSING" 1 "something went wrong"
  scenario broken-policy
  assert_status 1
  assert_output_has "required check: broken-policy: kinfctl check flags $UNKNOWN: inconclusive"
  assert_output_has "kinfctl could not check the input (exit 2)"
  assert_output_has "required check: broken-policy: kinfctl check flags $MISSING: inconclusive"
  assert_output_has "printed no E or W finding line"
}

# idle_cluster: both copies idle, Kinference's means 0, the gateway answers
# 200 naming pod <pod> (none: no x-inference-pod header).
idle_cluster() {
  answer GET 127.0.0.1:41001/metrics 'vllm:num_requests_running{model_name="sim-model"} 0
vllm:num_requests_waiting{model_name="sim-model"} 0'
  answer GET 127.0.0.1:41002/metrics 'vllm:num_requests_running{model_name="sim-model"} 0
vllm:num_requests_waiting{model_name="sim-model"} 0'
  answer GET 127.0.0.1:49001/metrics "kinference_worker_queued_prompts_mean30s{model=\"sim-model\",worker=\"$IP_A:8000\"} 0
kinference_worker_queued_prompts_mean30s{model=\"sim-model\",worker=\"$IP_B:8000\"} 0"
  if [ "$1" = none ]; then
    answer_headers POST "$GW" "HTTP/1.1 200 OK"
  else
    answer_headers POST "$GW" "HTTP/1.1 200 OK" "x-inference-pod: $1" "x-inference-namespace: kpg"
  fi
}

@test "busy-copies: with no evidence of step 1's copy, step 2 is not run and is inconclusive; the scenario exits 1" {
  demo
  in_effect sensitive-local "$EXAMPLE_SPEC"
  idle_cluster none
  scenario busy-copies
  assert_status 1
  assert_output_has "[inconclusive] step 2: not run: step 1 has no evidence of which copy served it"
  assert_output_has "required check: busy-copies step 2: the copy step 1 used is busy, the request goes to the other copy: inconclusive"
  assert_all_dead
}

@test "busy-copies: step 2 loads the copy step 1 used; queue signals that never settle make steps 2 and 3 inconclusive" {
  demo
  in_effect sensitive-local "$EXAMPLE_SPEC"
  idle_cluster "$POD_B"
  printf 'HTTP/1.1 200 OK\r\n\r\n' > "$(curl_key POST "$GW").5.headers"
  scenario busy-copies
  assert_status 1
  assert_eq "busy-copy-b-1" "$(grep -o 'busy-copy-[ab]-[0-9]*' "$STUB_CALL_LOG" | head -n 1)"
  assert_output_has "[pass] step 1: expected a local copy (copy-a or copy-b); got copy-b (HTTP 200)"
  assert_output_has "[inconclusive] step 2: expected copy-a (the copy step 1 did not use); got copy-b"
  assert_output_has "copy-b above 2 before=timeout"
  assert_output_has "the preconditions did not hold"
  assert_output_has "provider stand-in log for"
  assert_output_has "required check: busy-copies step 3: both copies busy, the request is refused naming the rule and the provider stand-in receives nothing: inconclusive"
  assert_output_has "[pass] step 4.1: expected a local copy (copy-a or copy-b); got copy-b"
  # The fifth gateway request (step 4.2) has no evidence of its copy.
  assert_output_has "[inconclusive] step 4.2: expected a local copy (copy-a or copy-b); got unknown"
  assert_output_has "required check: busy-copies step 4: load removed, requests are served again: inconclusive"
  assert_all_dead
}

# assert_all_dead: no port-forward or held request outlived the scenario.
assert_all_dead() {
  all_dead "$STUB_PF_PIDS" || return 1
  if [ -s "$STUB_HOLD_PIDS" ]; then all_dead "$STUB_HOLD_PIDS" || return 1; fi
}

@test "summary: an observation is labelled as unscored and never changes the exit code" {
  lib "scn_required one pass; scn_observation 'step 5' 'observed: copy-a'; scn_summary"
  assert_status 0
  assert_output_has "observation (not scored): step 5: observed: copy-a"
  assert_output_lacks "capability finding"
  assert_output_has "result: all 1 required check(s) passed"
}

@test "summary: a not-demonstrated finding leaves the exit code 0 when every required check passed" {
  lib "scn_required one pass; scn_required two pass; scn_finding 'cache steered the choice' not-demonstrated; scn_summary"
  assert_status 0
  assert_output_has "required check: one: pass"
  assert_output_has "capability finding: cache steered the choice: not-demonstrated"
  assert_output_has "result: all 2 required check(s) passed"
}

@test "summary: an inconclusive required check is not a pass: exit 1" {
  lib "scn_required one pass; scn_required two inconclusive; scn_finding f demonstrated; scn_summary"
  assert_status 1
  assert_output_has "required check: two: inconclusive"
  assert_output_has "result: 1 of 2 required check(s) did not pass"
}

@test "summary: a failed required check is exit 1; with none recorded it refuses" {
  lib "scn_required one fail; scn_summary"
  assert_status 1
  assert_output_has "required check: one: fail"
  lib "scn_summary"
  assert_status 1
  assert_output_has "no required check was recorded"
}

@test "scn_verdict: any precondition that did not settle or verify makes the step inconclusive, whatever happened" {
  lib "scn_verdict copy-b '$(cat "$TRACES/send-copy-b.json")' 'a=settled' 'warm=verified'"
  assert_eq pass "$output"
  lib "scn_verdict copy-b '$(cat "$TRACES/send-copy-b.json")' 'a=settled' 'warm=unverified'"
  assert_eq inconclusive "$output"
  lib "scn_verdict copy-b '$(cat "$TRACES/send-copy-b.json")' 'a above 2 before=settled' 'a above 2 after=changed'"
  assert_eq inconclusive "$output"
  lib "scn_verdict copy-a '$(cat "$TRACES/send-copy-b.json")' 'idle=timeout'"
  assert_eq inconclusive "$output"
}

@test "scn_provider_verdict: present fails, uncovered never passes" {
  lib "scn_provider_verdict pass absent; scn_provider_verdict pass present; scn_provider_verdict pass uncovered; scn_provider_verdict inconclusive present; scn_provider_verdict fail uncovered"
  assert_eq "$(printf 'pass\nfail\ninconclusive\nfail\nfail')" "$output"
}

@test "scn_rejection_verdict: pass only on 1 with an E or W line" {
  lib "scn_rejection_verdict 1 '$E_LINE'; scn_rejection_verdict 1 '$W_LINE'; scn_rejection_verdict 1 'no findings'; scn_rejection_verdict 0 '$E_LINE'; scn_rejection_verdict 2 '$E_LINE'; scn_rejection_verdict 3 x"
  assert_eq "$(printf 'pass\npass\ninconclusive\nfail\ninconclusive\ninconclusive')" "$output"
}

@test "scn_served_copy: a copy only for a 200 the evidence attributes" {
  lib "for t in copy-a copy-b provider refused unknown; do scn_served_copy \"\$(cat '$TRACES'/send-\$t.json)\"; done"
  assert_eq "$(printf 'copy-a\ncopy-b\nunknown\nunknown\nunknown')" "$output"
}

@test "scn_step puts the verdict in front of the report line; scn_why offers no reason when preconditions failed" {
  lib "scn_step fail 2 copy-a '$(cat "$TRACES/send-copy-b.json")' 'copy-b was busy' policy-reading"
  assert_eq "[fail] step 2: expected copy-a; got copy-b (HTTP 200); the policy intended: copy-b was busy" "$output"
  lib "scn_why 'copy-b was busy' 'b=settled' 'a=changed'"
  assert_output_has "the preconditions did not hold"
  assert_output_lacks "copy-b was busy"
}

@test "scn_step: on fail or inconclusive the explanation is labelled as what the policy intended" {
  lib "scn_step inconclusive 2 copy-a '$(cat "$TRACES/send-copy-b.json")' 'copy-b was busy' policy-reading"
  assert_eq "[inconclusive] step 2: expected copy-a; got copy-b (HTTP 200); the policy intended: copy-b was busy" "$output"
  lib "scn_step pass 2 copy-b '$(cat "$TRACES/send-copy-b.json")' 'copy-a was busy' policy-reading"
  assert_output_has "; per the policy: copy-a was busy"
  assert_output_lacks "intended"
}

@test "scn_combine: fail wins, then inconclusive; pass only when every verdict passed" {
  lib "scn_combine pass pass; scn_combine pass inconclusive; scn_combine inconclusive fail; scn_combine pass"
  assert_eq "$(printf 'pass\ninconclusive\nfail\npass')" "$output"
}

@test "scn_summary: a missing KINFERENCE_VERSION stops it, naming the variable" {
  lib "unset KINFERENCE_VERSION; scn_required one pass; scn_summary"
  assert_status 1
  assert_output_has "KINFERENCE_VERSION is not set"
  assert_output_lacks "unknown"
}

@test "scn_step5_observation: a neutral observation that cites the control" {
  lib "scn_step5_observation settled copy-a copy-a; scn_step5_observation changed copy-a copy-b; scn_step5_observation settled unknown copy-a"
  assert_eq "$(printf 'observed: Kinference picked copy-a; the no-cache control (step 3) went to copy-a; reported, not scored
inconclusive: the preconditions did not hold (destination copy-a; the no-cache control (step 3) went to copy-b); reported, not scored
inconclusive: no evidence of the serving copy (the no-cache control (step 3) went to copy-a); reported, not scored')" "$output"
  assert_output_lacks "decision"
  assert_output_lacks "balanc"
}

@test "broken-policy: says flagged and prints kinfctl's own error and warning counts" {
  demo
  in_effect sensitive-local "$EXAMPLE_SPEC"
  kinfctl_says "$UNKNOWN" 1 "$W_LINE
1 policy checked, 1 with findings: 0 error(s), 1 warning(s)"
  kinfctl_says "$MISSING" 1 "$E_LINE"
  scenario broken-policy
  assert_status 0
  assert_output_has "[pass] $UNKNOWN: expected kinfctl to flag it; flagged by kinfctl (exit 1; kinfctl counted 0 error(s), 1 warning(s))"
  assert_output_has "[pass] $MISSING: expected kinfctl to flag it; flagged by kinfctl (exit 1; kinfctl printed no count line)"
  assert_output_lacks "rejected it"
}

# cache_cluster: both copies idle with no prefix-cache counter, Kinference's
# means and index at 0, resets that wake, warms that answer but never reach
# the index, and the gateway answering 200 from copy-b.
cache_cluster() {
  local p
  idle_cluster "$POD_B"
  answer GET 127.0.0.1:49001/metrics "kinference_index_blocks 0
kinference_index_workers 0
kinference_worker_queued_prompts_mean30s{model=\"sim-model\",worker=\"$IP_A:8000\"} 0
kinference_worker_queued_prompts_mean30s{model=\"sim-model\",worker=\"$IP_B:8000\"} 0"
  for p in 41001 41002; do
    answer POST "127.0.0.1:$p/sleep" '{}'
    answer POST "127.0.0.1:$p/wake_up" '{}'
    answer GET "127.0.0.1:$p/is_sleeping" '{"is_sleeping":false}'
    answer POST "127.0.0.1:$p/v1/chat/completions" '{"usage":{"prompt_tokens":64}}'
  done
}

@test "cache-vs-load: an unverified warm makes the finding inconclusive; only step 4 is a required check" {
  demo
  in_effect sensitive-local "$EXAMPLE_SPEC"
  cache_cluster
  scenario cache-vs-load
  assert_status 1
  assert_output_has "copy-a warm=unverified"
  assert_output_has "membership before step 1: [{\"name\":\"$POD_A\""
  assert_output_has "membership after step 2: [{\"name\":\"$POD_A\""
  assert_output_has "evidence: step 1 went to copy-b after the caches were reset and copy-a was warmed directly; step 2 went to copy-b after the caches were reset and copy-b was warmed directly"
  assert_output_has "capability finding: cache steered the choice (cache-vs-load steps 1 and 2): inconclusive"
  assert_output_has "required check: cache-vs-load step 4: the warm copy is busy, P goes to the cold idle copy: inconclusive"
  assert_eq 1 "$(grep -c '^required check:' <<<"$output")"
  assert_output_has "observation (not scored): step 5: cache against light load (cache-vs-load step 5): inconclusive"
  assert_output_lacks "capability finding: step 5"
  assert_output_lacks "decision"
  assert_all_dead
}

@test "an unknown scenario name lists the three scenarios" {
  local rp="$REPO_ROOT/demos/routing-policy"
  lib "scn_check_name '$rp' no-such"
  assert_status 1
  assert_output_has "unknown scenario 'no-such'; the scenarios are: broken-policy busy-copies cache-vs-load"
  assert_output_lacks "prelude"
  lib "scn_check_name '$rp' busy-copies && scn_check_name '$rp' cache-vs-load && scn_check_name '$rp' broken-policy && echo ok"
  assert_eq ok "$output"
}

@test "scn_check_name reads the demo's own scenario list" {
  mkdir -p "$WORK/other-demo/scenarios"
  : > "$WORK/other-demo/scenarios/prelude.sh"
  : > "$WORK/other-demo/scenarios/size.sh"
  lib "scn_check_name '$WORK/other-demo' size && echo ok"
  assert_eq ok "$output"
  lib "scn_check_name '$WORK/other-demo' busy-copies"
  assert_status 1
  assert_output_has "the scenarios are: size"
}

@test "just run with an unknown scenario lists the three before reading any config" {
  command -v just > /dev/null || skip "just is not installed"
  run just --justfile "$REPO_ROOT/demos/routing-policy/Justfile" --working-directory "$REPO_ROOT/demos/routing-policy" run no-such
  assert_status 1
  assert_output_has "unknown scenario 'no-such'; the scenarios are: broken-policy busy-copies cache-vs-load"
}
