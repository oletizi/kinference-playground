load scenario_helpers

# The provider-burst demo (demos/provider-burst): its scenario, run against
# the stubs, and the helpers it adds (the provider log bracketed by two
# markers, the decision-outcome deltas, the pinned policy). Every assertion
# stands on its own line and uses a failing helper (see test/helpers.bash).

DEMO_SRC="$REPO_ROOT/demos/provider-burst"
SCRIPT="$DEMO_SRC/scenarios/provider-burst.sh"
POLICY_RES=inferencepolicies.kinference.buoyant.io
POOL_RES=inferencepools.kinference.buoyant.io
PB_FIXTURE="$REPO_ROOT/test/fixtures/provider-burst-policy.spec.json"
PB_SPEC="$(cat "$PB_FIXTURE")"
RULE=burst-to-provider
PPOD=provider-standin-654899f8c-jrg5z
PROVIDER_PODS="get pods -n kpg-provider -l app.kubernetes.io/name=provider-standin -o json"
# The clock and the "random" bytes come from test/stubs/fixed, so the ids
# the scenario makes are known here.
NOW=2026-11-25T03:09:30Z
RID1=kpg-1795576128-ab12cd34-step-1
RID3=kpg-1795576128-ab12cd34-step-3
MARK=kpg-mark-0123456789abcdef0123456789abcdef
M_BEFORE="$MARK-before-step-3"
M_AFTER="$MARK-after-step-3"
REFUSAL='every candidate was excluded by rule `burst-to-provider` (onEmpty: Reject)'

# demo: a scratch demo directory (config.local.env for the existing
# provider, the real pins.env and policies).
demo() {
  DEMO="$WORK/demo"
  mkdir -p "$DEMO/.state/bin"
  ln -s "$DEMO_SRC/policies" "$DEMO/policies"
  ln -s "$REPO_ROOT/base/pins.env" "$DEMO/pins.env"
  printf 'PROVIDER=existing\nKUBE_CONTEXT=ctx-a\nGATEWAY_LOCAL_PORT=%s\nNAMESPACE=kpg\n' "$GW_PORT" > "$DEMO/config.local.env"
}

# in_effect <name> <spec-json>: the pool's policyRef names <name>, whose spec
# is <spec-json>, Accepted for its generation and referenced by the pool.
in_effect() {
  reply kubectl "get $POOL_RES inference-pool -n kpg -o json" "$(jq -n --arg n "$1" \
    '{spec: {policyRef: {group: "kinference.buoyant.io", kind: "InferencePolicy", name: $n}}}')"
  reply kubectl "get $POLICY_RES $1 -n kpg --ignore-not-found -o json" "$(jq -n --arg n "$1" --argjson s "$2" \
    '{metadata: {name: $n, generation: 1}, spec: $s,
      status: {referencedBy: ["inference-pool"], conditions: [{type: "Accepted", status: "True", observedGeneration: 1}]}}')"
}

# gw_reply <n> <status-line> [header-line]...: the n-th gateway request's headers.
gw_reply() {
  local f n="$1"
  f="$(curl_key POST "$GW").$n.headers"
  shift
  printf '%s\r\n' "$@" > "$f"
  printf '\r\n' >> "$f"
}

# provider_log <line>...: the provider stand-in's log since NOW.
provider_log() {
  reply kubectl "logs -n kpg-provider pod/$PPOD --since-time=$NOW" "$(printf '%s\n' "$@")"
}

# admin <n|default> <mean> <chosen> [rejected]: Kinference's admin /metrics
# (the n-th read, or every read with no n-th answer): both copies' queue
# means, and the decision-outcome counters (none when <chosen> is "-").
admin() {
  local body="kinference_worker_queued_prompts_mean30s{model=\"sim-model\",worker=\"$IP_A:8000\"} $2
kinference_worker_queued_prompts_mean30s{model=\"sim-model\",worker=\"$IP_B:8000\"} $2"
  if [ "$3" != - ]; then body="$body
kinference_policy_decisions_total{outcome=\"chosen\"} $3"; fi
  if [ -n "${4:-}" ]; then body="$body
kinference_policy_decisions_total{outcome=\"rejected_on_empty\"} $4"; fi
  if [ "$1" = default ]; then answer GET 127.0.0.1:49001/metrics "$body"; else answer GET 127.0.0.1:49001/metrics "$body" "$1"; fi
}

# burst_cluster: a cluster that behaves as a recorded run on these pins showed. The scenario reads
# Kinference's admin metrics in this order: 1-4 the two idle waits; 5 and 6
# step 1's decision reads around its request; 7 step 2's first decision
# read, 8-11 its settles, 12-15 its after-reads, 16 its last decision read;
# 17-26 the same for step 3. From read 7 both copies are busy (queue means
# 5). The decision counters move by one chosen in steps 1 and 2 and one
# rejected_on_empty in step 3. The gateway answers step 1 from copy-a, step
# 2 from the provider stand-in and refuses step 3 naming the rule; the
# provider stand-in's log holds both step 3 markers, in order, and not the
# request.
burst_cluster() {
  local i
  for i in 1 2 3 4 5; do admin "$i" 0 -; done
  admin 6 0 1
  for i in 7 8 9 10 11 12 13 14 15; do admin "$i" 5 1; done
  for i in 16 17 18 19 20 21 22 23 24 25; do admin "$i" 5 2; done
  admin default 5 2 1
  smetrics 41001 1; smetrics 41001 2
  smetrics 41002 1; smetrics 41002 2
  gw_reply 1 "HTTP/1.1 200 OK" "x-inference-pod: $POD_A" "x-inference-namespace: kpg"
  gw_reply 2 "HTTP/1.1 200 OK" "x-inference-pod: $PPOD" "x-inference-namespace: kpg-provider"
  gw_reply 3 "HTTP/1.1 403 Forbidden"
  answer POST "$GW" "$REFUSAL" 3
  reply kubectl "$PROVIDER_PODS" "$(jq -n --arg n "$PPOD" \
    '{items: [{metadata: {name: $n}, status: {containerStatuses: [{state: {running: {startedAt: "2026-11-25T01:00:00Z"}}}]}}]}')"
  answer POST 127.0.0.1:41003/v1/chat/completions '{"usage":{"prompt_tokens":4}}'
  provider_log "POST /v1/chat/completions" "	X-Request-Id: $M_BEFORE" "POST /v1/chat/completions" "	X-Request-Id: $M_AFTER"
}

# scenario: run provider-burst.sh against the stubs, every wait cut to one read.
scenario() {
  run env PATH="$REPO_ROOT/test/stubs/fixed:$REPO_ROOT/test/stubs/scenario:/usr/bin:/bin" INSTALL_DEMO_DIR="$DEMO" \
    SCN_IDLE_TIMEOUT=0 SCN_BUSY_SETTLE_TIMEOUT=0 SCN_BELOW_SETTLE_TIMEOUT=0 SCN_PROVIDER_LOG_SECONDS=0 \
    bash "$SCRIPT" ctx-a
}

# lib <shell>: run with lib/scenario_run.sh and what it builds on loaded.
lib() {
  run env PATH="$REPO_ROOT/test/stubs/fixed:$REPO_ROOT/test/stubs/scenario:/usr/bin:/bin" bash -c \
    "source '$REPO_ROOT/lib/common.sh'; source '$REPO_ROOT/lib/policy.sh'; source '$REPO_ROOT/lib/scenario.sh'; source '$REPO_ROOT/lib/findings.sh'; source '$REPO_ROOT/lib/scenario_run.sh'; NAMESPACE=kpg; GATEWAY_LOCAL_PORT=$GW_PORT; MODEL_NAME=sim-model; KINFERENCE_VERSION=9.9.9; $1"
}

# assert_all_dead: no port-forward or held request outlived the scenario.
assert_all_dead() {
  all_dead "$STUB_PF_PIDS" || return 1
  if [ -s "$STUB_HOLD_PIDS" ]; then all_dead "$STUB_HOLD_PIDS" || return 1; fi
}

STEP1_CHECK="required check: provider-burst step 1: every copy idle, a burst-app request is served locally"
STEP2_CHECK="required check: provider-burst step 2: every copy busy, a burst-app request is served by the provider stand-in"
STEP3_CHECK="required check: provider-burst step 3: every copy busy, a burst-restricted request is refused naming the rule and the provider stand-in receives nothing"

@test "idle burst-app request served locally is pass" {
  demo
  in_effect provider-burst "$PB_SPEC"
  burst_cluster
  scenario
  assert_output_has "[pass] step 1: expected a local copy (copy-a or copy-b); got copy-a (HTTP 200); per the policy: " || return 1
  assert_output_has "$STEP1_CHECK: pass" || return 1
  assert_log "curl POST http://$GW rid=$RID1 tenant=burst-app " || return 1
  assert_output_has 'decision outcome (kinference_policy_decisions_total): {outcome="chosen"} +1' || return 1
  assert_output_has "a counter over all of Kinference's traffic, not a receipt for this request; shown, not scored" || return 1
  assert_all_dead
}

@test "idle burst-app request served by the provider stand-in is fail" {
  demo
  in_effect provider-burst "$PB_SPEC"
  burst_cluster
  gw_reply 1 "HTTP/1.1 200 OK" "x-inference-pod: $PPOD" "x-inference-namespace: kpg-provider"
  scenario
  assert_status 1 || return 1
  assert_output_has "[fail] step 1: expected a local copy (copy-a or copy-b); got provider (HTTP 200); the policy intended: " || return 1
  assert_output_has "$STEP1_CHECK: fail" || return 1
}

# Ruling 1 of the plan's ledger: on this stack the provider-served response
# names its destination in x-inference-pod (set by the simulator stand-in
# itself), so step 2's evidence is the response, not the provider's log.
@test "busy burst-app request served by provider, named by its x-inference-pod, is pass" {
  demo
  in_effect provider-burst "$PB_SPEC"
  burst_cluster
  scenario
  assert_output_has "copy-a above 2 before=settled, copy-b above 2 before=settled, copy-a above 2 after=settled, copy-b above 2 after=settled" || return 1
  assert_output_has "[pass] step 2: expected the provider stand-in; got provider (HTTP 200); per the policy: " || return 1
  assert_output_has "$STEP2_CHECK: pass" || return 1
  assert_output_has "The simulator stand-in sets this header itself" || return 1
  assert_output_has "an external provider would not send one" || return 1
  assert_output_has "$(printf '%s\n%s' "[pass] step 2: expected the provider stand-in; got provider (HTTP 200); per the policy: both copies had more than 2 queued prompts, so avoid-busy-replicas dropped both; the provider stand-in was the only candidate left, so the request burst to it" \
    '  decision outcome (kinference_policy_decisions_total): {outcome="chosen"} +1')" || return 1
}

@test "busy burst-app request with no destination header is inconclusive" {
  demo
  in_effect provider-burst "$PB_SPEC"
  burst_cluster
  gw_reply 2 "HTTP/1.1 200 OK"
  scenario
  assert_status 1 || return 1
  assert_output_has "[inconclusive] step 2: expected the provider stand-in; got unknown (HTTP 200)" || return 1
  assert_output_has "$STEP2_CHECK: inconclusive" || return 1
}

@test "restricted tenant refused with no dispatch is pass" {
  demo
  in_effect provider-burst "$PB_SPEC"
  burst_cluster
  scenario
  assert_status 0 || return 1
  assert_log "curl POST http://127\.0\.0\.1:41003/v1/chat/completions rid=$M_BEFORE " || return 1
  assert_log "curl POST http://$GW rid=$RID3 tenant=burst-restricted " || return 1
  assert_log "curl POST http://127\.0\.0\.1:41003/v1/chat/completions rid=$M_AFTER " || return 1
  [ "$(grep -n "rid=$M_BEFORE " "$STUB_CALL_LOG" | cut -d: -f1)" -lt "$(grep -n "rid=$RID3 " "$STUB_CALL_LOG" | cut -d: -f1)" ] || return 1
  [ "$(grep -n "rid=$RID3 " "$STUB_CALL_LOG" | cut -d: -f1)" -lt "$(grep -n "rid=$M_AFTER " "$STUB_CALL_LOG" | cut -d: -f1)" ] || return 1
  assert_output_has "provider stand-in log for $RID3, between markers $M_BEFORE and $M_AFTER: absent" || return 1
  assert_output_has "[pass] step 3: expected refused (HTTP 403) by rule $RULE, nothing sent to the provider stand-in; got none (HTTP 403, rule $RULE); Kinference reported: every candidate was excluded by rule \`$RULE\` (per the policy: " || return 1
  assert_output_has "$STEP3_CHECK: pass" || return 1
  assert_output_has 'decision outcome (kinference_policy_decisions_total): {outcome="rejected_on_empty"} +1 (' || return 1
  assert_output_has "result: all 3 required check(s) passed" || return 1
  assert_all_dead
}

@test "restricted tenant served anywhere is fail" {
  demo
  in_effect provider-burst "$PB_SPEC"
  burst_cluster
  gw_reply 3 "HTTP/1.1 200 OK" "x-inference-pod: $PPOD" "x-inference-namespace: kpg-provider"
  provider_log "	X-Request-Id: $M_BEFORE" "	X-Request-Id: $RID3" "	X-Request-Id: $M_AFTER"
  scenario
  assert_status 1 || return 1
  assert_output_has "[fail] step 3: expected refused (HTTP 403) by rule $RULE" || return 1
  assert_output_has "$STEP3_CHECK: fail" || return 1
  rm -f "$STUB_FIXTURES"/*/*.calls
  : > "$STUB_CALL_LOG"
  gw_reply 3 "HTTP/1.1 200 OK" "x-inference-pod: $POD_B" "x-inference-namespace: kpg"
  provider_log "	X-Request-Id: $M_BEFORE" "	X-Request-Id: $M_AFTER"
  scenario
  assert_status 1 || return 1
  assert_output_has "[fail] step 3: expected refused (HTTP 403) by rule $RULE, nothing sent to the provider stand-in; got copy-b (HTTP 200)" || return 1
  assert_output_has "$STEP3_CHECK: fail" || return 1
}

# Ruling 2: "not dispatched" needs the provider's log bracketed by a marker
# before the request and one after; a marker after it alone is not coverage.
@test "restricted refusal without both coverage markers is inconclusive" {
  demo
  in_effect provider-burst "$PB_SPEC"
  burst_cluster
  provider_log "	X-Request-Id: $M_AFTER"
  scenario
  assert_status 1 || return 1
  assert_output_has "provider stand-in log for $RID3, between markers $M_BEFORE and $M_AFTER: uncovered" || return 1
  assert_output_has "[inconclusive] step 3: expected refused (HTTP 403) by rule $RULE" || return 1
  assert_output_has "$STEP3_CHECK: inconclusive" || return 1
}

@test "restricted refusal with the request ID between the markers is fail" {
  demo
  in_effect provider-burst "$PB_SPEC"
  burst_cluster
  provider_log "	X-Request-Id: $M_BEFORE" "	X-Request-Id: $RID3" "	X-Request-Id: $M_AFTER"
  scenario
  assert_status 1 || return 1
  assert_output_has "between markers $M_BEFORE and $M_AFTER: present" || return 1
  assert_output_has "[fail] step 3: expected refused (HTTP 403) by rule $RULE" || return 1
  assert_output_has "$STEP3_CHECK: fail" || return 1
}

@test "provider_bracket: markers out of order, or ids that only contain an id, are not coverage" {
  burst_cluster
  provider_log "	X-Request-Id: $M_AFTER" "	X-Request-Id: $M_BEFORE"
  lib "trap scn_cleanup EXIT; gw_open ctx-a; provider_bracket $RID3 $M_BEFORE $M_AFTER $NOW"
  assert_eq uncovered "${lines[${#lines[@]}-1]}" || return 1
  provider_log "	X-Request-Id: $M_BEFORE-x" "	X-Request-Id: x-$RID3" "	X-Request-Id: $M_AFTER-x"
  lib "trap scn_cleanup EXIT; gw_open ctx-a; provider_bracket $RID3 $M_BEFORE $M_AFTER $NOW"
  assert_eq uncovered "${lines[${#lines[@]}-1]}" || return 1
  provider_log "	X-Request-Id: $M_BEFORE" "	X-Request-Id: x-$RID3" "	X-Request-Id: $M_AFTER"
  lib "trap scn_cleanup EXIT; gw_open ctx-a; provider_bracket $RID3 $M_BEFORE $M_AFTER $NOW"
  assert_eq absent "${lines[${#lines[@]}-1]}" || return 1
}

@test "provider_bracket: a provider container started after the since time is uncovered" {
  burst_cluster
  reply kubectl "$PROVIDER_PODS" "$(jq -n --arg n "$PPOD" \
    '{items: [{metadata: {name: $n}, status: {containerStatuses: [{state: {running: {startedAt: "2026-11-25T03:10:00Z"}}}]}}]}')"
  lib "trap scn_cleanup EXIT; gw_open ctx-a; provider_bracket $RID3 $M_BEFORE $M_AFTER $NOW"
  assert_eq uncovered "${lines[${#lines[@]}-1]}" || return 1
  refute_log "logs -n kpg-provider"
}

@test "provider_marker_id: a 128-bit random id that no request id can contain" {
  lib "provider_marker_id before-step-3"
  assert_eq "$M_BEFORE" "$output"
}

@test "scn_decision_delta: only the series that moved, new series counted from 0" {
  lib "scn_decision_delta 'kinference_policy_decisions_total{outcome=\"chosen\"} 3
kinference_policy_decisions_total{outcome=\"rejected_on_empty\"} 1' 'kinference_policy_decisions_total{outcome=\"chosen\"} 3
kinference_policy_decisions_total{outcome=\"rejected_on_empty\"} 2
kinference_policy_decisions_total{outcome=\"unmatched\"} 1'"
  assert_eq '{outcome="rejected_on_empty"} +1; {outcome="unmatched"} +1' "$output" || return 1
  lib "scn_decision_delta '' ''"
  assert_eq "no outcome moved" "$output"
}

@test "a provider-burst run stops unless the provider-burst policy as shipped is in effect" {
  demo
  in_effect sensitive-local '{"rules":[{"name":"r"}]}'
  scenario
  assert_status 1 || return 1
  assert_output_has "In effect now: sensitive-local" || return 1
  assert_output_has "the provider-burst policy as shipped (policy provider-burst, spec sha256 " || return 1
  assert_output_has "git checkout -- demos/provider-burst/policies/provider-burst.yaml, then: just demo provider-burst policy-apply" || return 1
  refute_log "port-forward"
}

@test "the pinned provider-burst spec hash is the hash of the shipped spec fixture" {
  local pinned
  pinned="$(bash -c "source '$REPO_ROOT/lib/common.sh'; source '$REPO_ROOT/lib/policy.sh'; source '$REPO_ROOT/lib/scenario_run.sh'; printf '%s' \"\$SCN_BURST_SPEC_SHA256\"")" || return 1
  [ -n "$pinned" ] || return 1
  assert_eq "$pinned" "$(jq -cS . "$PB_FIXTURE" | shasum -a 256 | cut -d' ' -f1)"
}

@test "the shipped spec fixture is the spec of policies/provider-burst.yaml as kubectl reads it" {
  local k parsed
  k="$(command -v kubectl)" || { echo "kubectl is needed to read policies/provider-burst.yaml" >&2; return 1; }
  parsed="$("$k" annotate --local -f "$DEMO_SRC/policies/provider-burst.yaml" -o json kinference-playground-parse- | jq -cS '.spec')" || return 1
  assert_eq "$(jq -cS . "$PB_FIXTURE")" "$parsed"
}

@test "just run with an unknown scenario lists provider-burst before reading any config" {
  command -v just > /dev/null || skip "just is not installed"
  run just --justfile "$DEMO_SRC/Justfile" --working-directory "$DEMO_SRC" run no-such
  assert_status 1 || return 1
  assert_output_has "unknown scenario 'no-such'; the scenarios are: provider-burst" || return 1
}

@test "the provider-burst additions recipes say it has none" {
  command -v just > /dev/null || skip "just is not installed"
  run just --justfile "$DEMO_SRC/Justfile" --working-directory "$DEMO_SRC" additions-install
  assert_status 0 || return 1
  assert_output_has "provider-burst has no additions" || return 1
  run just --justfile "$DEMO_SRC/Justfile" --working-directory "$DEMO_SRC" additions-remove
  assert_status 0 || return 1
  assert_output_has "provider-burst has no additions" || return 1
}
