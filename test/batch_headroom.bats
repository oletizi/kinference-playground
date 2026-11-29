load scenario_helpers

# The batch-headroom demo (demos/batch-headroom): its scenario, run against
# the stubs, the replenishing hold it uses, each copy's log bracketed by two
# markers, the pinned policy, and its README. Every assertion stands on its
# own line and uses a failing helper (see test/helpers.bash).

DEMO_SRC="$REPO_ROOT/demos/batch-headroom"
SCRIPT="$DEMO_SRC/scenarios/batch-headroom.sh"
README="$DEMO_SRC/README.md"
POLICY_RES=inferencepolicies.kinference.buoyant.io
POOL_RES=inferencepools.kinference.buoyant.io
BH_FIXTURE="$REPO_ROOT/test/fixtures/batch-headroom-policy.spec.json"
BH_SPEC="$(cat "$BH_FIXTURE")"
RULE=batch-needs-headroom
PPOD=provider-standin-654899f8c-jrg5z
# The clock and the "random" bytes come from test/stubs/fixed, so the ids
# the scenario makes are known here.
NOW=2026-11-25T03:09:30Z
RID1=kpg-1795576128-ab12cd34-step-1
RID2=kpg-1795576128-ab12cd34-step-2
RID3=kpg-1795576128-ab12cd34-step-3
MARK=kpg-mark-0123456789abcdef0123456789abcdef
A_BEFORE="$MARK-before-step-2-copy-a"
A_AFTER="$MARK-after-step-2-copy-a"
B_BEFORE="$MARK-before-step-2-copy-b"
B_AFTER="$MARK-after-step-2-copy-b"
REFUSAL='every candidate was excluded by rule `batch-needs-headroom` (onEmpty: Reject)'

STEP1_CHECK="required check: batch-headroom step 1: copy-a over the limit, a batch-jobs request is served by copy-b, the copy with room to spare"
STEP2_CHECK="required check: batch-headroom step 2: every copy over the limit, a batch-jobs request is refused naming the rule and neither copy receives it"
STEP3_CHECK="required check: batch-headroom step 3: every copy over the limit, a batch-interactive request is served by a local copy"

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

# running_pod <copy> <pod> <ip>: the copy's one pod, running since before NOW.
running_pod() {
  reply kubectl "get pods -n kpg -l app.kubernetes.io/name=$1 -o json" \
    "$(jq -n --arg n "$2" --arg ip "$3" '{items: [{metadata: {name: $n, uid: ("uid-" + $n)},
      status: {podIP: $ip, containerStatuses: [{restartCount: 0, state: {running: {startedAt: "2026-11-25T01:00:00Z"}}}]}}]}')"
}

# copy_log <pod> <line>...: that copy's log since NOW.
copy_log() {
  local pod="$1"
  shift
  reply kubectl "logs -n kpg pod/$pod --since-time=$NOW" "$(printf '%s\n' "$@")"
}

# admin <n|default> <a-mean> <b-mean> <chosen> [rejected]: Kinference's admin
# /metrics (the n-th read, or every read with no n-th answer): the copies'
# queue means and the decision-outcome counters (none when <chosen> is "-").
admin() {
  local body="kinference_worker_queued_prompts_mean30s{model=\"sim-model\",worker=\"$IP_A:8000\"} $2
kinference_worker_queued_prompts_mean30s{model=\"sim-model\",worker=\"$IP_B:8000\"} $3"
  if [ "$4" != - ]; then body="$body
kinference_policy_decisions_total{outcome=\"chosen\"} $4"; fi
  if [ -n "${5:-}" ]; then body="$body
kinference_policy_decisions_total{outcome=\"rejected_on_empty\"} $5"; fi
  if [ "$1" = default ]; then answer GET 127.0.0.1:49001/metrics "$body"; else answer GET 127.0.0.1:49001/metrics "$body" "$1"; fi
}

# batch_cluster: a cluster that behaves as in a recorded run. The scenario
# reads Kinference's admin metrics in this order: 1-4 the two idle waits;
# 5 step 1's first decision read, 6-9 its settles (copy-a above, copy-b
# below), 10-13 its after-reads, 14 its last decision read; 15-24 the same
# for step 2 and 25-34 for step 3. From read 5 copy-a is over the limit
# (mean 5), from read 15 both are. The decision counters move by one chosen
# in step 1, one rejected_on_empty in step 2 and one chosen in step 3. The
# gateway answers step 1 from copy-b, refuses step 2 naming the rule and
# answers step 3 from copy-a; each copy's log holds its two step 2 markers,
# in order, and not the request.
batch_cluster() {
  local i
  running_pod copy-a "$POD_A" "$IP_A"
  running_pod copy-b "$POD_B" "$IP_B"
  for i in 1 2 3 4; do admin "$i" 0 0 -; done
  for i in 5 6 7 8 9 10 11 12 13; do admin "$i" 5 0 -; done
  admin 14 5 0 1
  for i in 15 16 17 18 19 20 21 22 23; do admin "$i" 5 5 1; done
  for i in 24 25 26 27 28 29 30 31 32 33; do admin "$i" 5 5 1 1; done
  admin default 5 5 2 1
  smetrics 41001 1; smetrics 41001 2
  smetrics 41002 1; smetrics 41002 2
  gw_reply 1 "HTTP/1.1 200 OK" "x-inference-pod: $POD_B" "x-inference-namespace: kpg"
  gw_reply 2 "HTTP/1.1 403 Forbidden"
  answer POST "$GW" "$REFUSAL" 2
  gw_reply 3 "HTTP/1.1 200 OK" "x-inference-pod: $POD_A" "x-inference-namespace: kpg"
  answer POST 127.0.0.1:41001/v1/chat/completions '{"usage":{"prompt_tokens":4}}'
  answer POST 127.0.0.1:41002/v1/chat/completions '{"usage":{"prompt_tokens":4}}'
  copy_log "$POD_A" "POST /v1/chat/completions" "	X-Request-Id: $A_BEFORE" "	X-Request-Id: $A_AFTER"
  copy_log "$POD_B" "POST /v1/chat/completions" "	X-Request-Id: $B_BEFORE" "	X-Request-Id: $B_AFTER"
}

# scenario: run batch-headroom.sh against the stubs, every wait cut to one read.
scenario() {
  run env PATH="$REPO_ROOT/test/stubs/fixed:$REPO_ROOT/test/stubs/scenario:/usr/bin:/bin" INSTALL_DEMO_DIR="$DEMO" \
    SCN_IDLE_TIMEOUT=0 SCN_BUSY_SETTLE_TIMEOUT=0 SCN_BELOW_SETTLE_TIMEOUT=0 SCN_PROVIDER_LOG_SECONDS=0 \
    bash "$SCRIPT" ctx-a
}

# assert_all_dead: no port-forward or held request outlived the scenario.
assert_all_dead() {
  all_dead "$STUB_PF_PIDS" || return 1
  all_dead "$STUB_HOLD_PIDS"
}

# line_of <pattern>: the call log's first line number matching <pattern>.
line_of() { grep -n -e "$1" "$STUB_CALL_LOG" | head -n 1 | cut -d: -f1; }

@test "batch served by the spare copy is pass" {
  demo
  in_effect batch-headroom "$BH_SPEC"
  batch_cluster
  scenario
  assert_output_has "copy-a above 2 before=settled, copy-b below 2 before=settled, copy-a above 2 after=settled, copy-b below 2 after=settled" || return 1
  assert_output_has "[pass] step 1: expected copy-b, the copy with room to spare; got copy-b (HTTP 200); per the policy: copy-a had more than 2 queued prompts, so no-headroom dropped it; copy-b had room to spare and was the only candidate left" || return 1
  assert_output_has "$STEP1_CHECK: pass" || return 1
  assert_log "curl POST http://$GW rid=$RID1 tenant=batch-jobs " || return 1
  assert_output_has 'decision outcome (kinference_policy_decisions_total): {outcome="chosen"} +1' || return 1
  # The hold: six loops on copy-a, 30-word, non-streamed requests with
  # max_tokens 30, straight to its Service, before step 1's request.
  assert_eq 6 "$(grep -c 'curl POST http://127\.0\.0\.1:41001/v1/chat/completions rid=kpg-[0-9]*-[0-9a-f]*-busy-copy-a-[1-6]-1 ' "$STUB_CALL_LOG")" || return 1
  assert_log 'rid=kpg-[0-9]*-[0-9a-f]*-busy-copy-a-1-1 .*"max_tokens":30,"stream":false' || return 1
  assert_log 'rid=kpg-[0-9]*-[0-9a-f]*-busy-copy-a-1-1 .* busy30"' || return 1
  refute_log 'busy31'
  [ "$(line_of 'busy-copy-a-6-1 ')" -lt "$(line_of "rid=$RID1 ")" ] || return 1
  [ "$(line_of "rid=$RID1 ")" -lt "$(line_of 'busy-copy-b-1-1 ')" ] || return 1
  assert_all_dead
}

@test "batch served by the busy copy is fail" {
  demo
  in_effect batch-headroom "$BH_SPEC"
  batch_cluster
  gw_reply 1 "HTTP/1.1 200 OK" "x-inference-pod: $POD_A" "x-inference-namespace: kpg"
  scenario
  assert_status 1 || return 1
  assert_output_has "[fail] step 1: expected copy-b, the copy with room to spare; got copy-a (HTTP 200); the policy intended: " || return 1
  assert_output_has "$STEP1_CHECK: fail" || return 1
}

@test "batch refused when every copy is over the limit is pass" {
  demo
  in_effect batch-headroom "$BH_SPEC"
  batch_cluster
  scenario
  assert_status 0 || return 1
  assert_log "curl POST http://127\.0\.0\.1:41001/v1/chat/completions rid=$A_BEFORE " || return 1
  assert_log "curl POST http://127\.0\.0\.1:41002/v1/chat/completions rid=$B_BEFORE " || return 1
  assert_log "curl POST http://$GW rid=$RID2 tenant=batch-jobs " || return 1
  assert_log "curl POST http://127\.0\.0\.1:41001/v1/chat/completions rid=$A_AFTER " || return 1
  assert_log "curl POST http://127\.0\.0\.1:41002/v1/chat/completions rid=$B_AFTER " || return 1
  [ "$(line_of "rid=$A_BEFORE ")" -lt "$(line_of "rid=$RID2 ")" ] || return 1
  [ "$(line_of "rid=$B_BEFORE ")" -lt "$(line_of "rid=$RID2 ")" ] || return 1
  [ "$(line_of "rid=$RID2 ")" -lt "$(line_of "rid=$A_AFTER ")" ] || return 1
  [ "$(line_of "rid=$RID2 ")" -lt "$(line_of "rid=$B_AFTER ")" ] || return 1
  assert_output_has "copy-a log for $RID2, between markers $A_BEFORE and $A_AFTER: absent" || return 1
  assert_output_has "copy-b log for $RID2, between markers $B_BEFORE and $B_AFTER: absent" || return 1
  assert_output_has "[pass] step 2: expected refused (HTTP 403) by rule $RULE, nothing sent to either copy; got none (HTTP 403, rule $RULE); Kinference reported: every candidate was excluded by rule \`$RULE\` (per the policy: both copies had more than 2 queued prompts, so no-headroom dropped both; the batch rule considers local copies only, so nothing was left and onEmpty is Reject)" || return 1
  assert_output_has "$STEP2_CHECK: pass" || return 1
  assert_output_has 'decision outcome (kinference_policy_decisions_total): {outcome="rejected_on_empty"} +1 (' || return 1
}

@test "batch refusal with one copy's markers missing is inconclusive" {
  demo
  in_effect batch-headroom "$BH_SPEC"
  batch_cluster
  copy_log "$POD_B" "	X-Request-Id: $B_AFTER"
  scenario
  assert_status 1 || return 1
  assert_output_has "copy-a log for $RID2, between markers $A_BEFORE and $A_AFTER: absent" || return 1
  assert_output_has "copy-b log for $RID2, between markers $B_BEFORE and $B_AFTER: uncovered" || return 1
  assert_output_has "[inconclusive] step 2: expected refused (HTTP 403) by rule $RULE" || return 1
  assert_output_has "$STEP2_CHECK: inconclusive" || return 1
}

@test "batch refusal with the request ID between a copy's markers is fail" {
  demo
  in_effect batch-headroom "$BH_SPEC"
  batch_cluster
  copy_log "$POD_A" "	X-Request-Id: $A_BEFORE" "	X-Request-Id: $RID2" "	X-Request-Id: $A_AFTER"
  scenario
  assert_status 1 || return 1
  assert_output_has "copy-a log for $RID2, between markers $A_BEFORE and $A_AFTER: present" || return 1
  assert_output_has "[fail] step 2: expected refused (HTTP 403) by rule $RULE" || return 1
  assert_output_has "$STEP2_CHECK: fail" || return 1
}

@test "a copy restarted after the step began leaves its log uncovered" {
  demo
  in_effect batch-headroom "$BH_SPEC"
  batch_cluster
  reply kubectl "get pods -n kpg -l app.kubernetes.io/name=copy-b -o json" \
    "$(jq -n --arg n "$POD_B" --arg ip "$IP_B" '{items: [{metadata: {name: $n, uid: ("uid-" + $n)},
      status: {podIP: $ip, containerStatuses: [{restartCount: 1, state: {running: {startedAt: "2026-11-25T03:10:00Z"}}}]}}]}')"
  scenario
  assert_status 1 || return 1
  assert_output_has "copy-b log for $RID2, between markers $B_BEFORE and $B_AFTER: uncovered" || return 1
  assert_output_has "$STEP2_CHECK: inconclusive" || return 1
}

@test "interactive 2xx naming a local copy while all are loaded is pass" {
  demo
  in_effect batch-headroom "$BH_SPEC"
  batch_cluster
  scenario
  assert_status 0 || return 1
  assert_log "curl POST http://$GW rid=$RID3 tenant=batch-interactive " || return 1
  assert_output_has "[pass] step 3: expected a local copy (copy-a or copy-b); got copy-a (HTTP 200); per the policy: the interactive rule excludes nothing, so both copies stayed candidates although both had more than 2 queued prompts, and select took the one with the lower predicted time to first token" || return 1
  assert_output_has "This shows only that interactive work was served locally while every copy was over the batch limit: not a latency guarantee, QoS scheduling, or protection of interactive performance." || return 1
  assert_output_has "$STEP3_CHECK: pass" || return 1
  assert_output_has "result: all 3 required check(s) passed" || return 1
  assert_all_dead
}

@test "interactive served by the provider is fail" {
  demo
  in_effect batch-headroom "$BH_SPEC"
  batch_cluster
  gw_reply 3 "HTTP/1.1 200 OK" "x-inference-pod: $PPOD" "x-inference-namespace: kpg-provider"
  scenario
  assert_status 1 || return 1
  assert_output_has "[fail] step 3: expected a local copy (copy-a or copy-b); got provider (HTTP 200); the policy intended: " || return 1
  assert_output_has "$STEP3_CHECK: fail" || return 1
}

@test "interactive step with a queue that drained around the request is inconclusive" {
  demo
  in_effect batch-headroom "$BH_SPEC"
  batch_cluster
  admin 31 2 5 1 1
  scenario
  assert_status 1 || return 1
  assert_output_has "copy-a above 2 after=changed" || return 1
  assert_output_has "[inconclusive] step 3: expected a local copy (copy-a or copy-b); got copy-a (HTTP 200)" || return 1
  assert_output_has "$STEP3_CHECK: inconclusive" || return 1
}

@test "hold_busy replenish: each loop sends the next request as soon as one completes, until released" {
  answer POST 127.0.0.1:41001/v1/chat/completions '{}'
  scn "trap scn_cleanup EXIT; gw_open ctx-a; STUB_BUSY_ANSWER=1; export STUB_BUSY_ANSWER; hold_busy copy-a 2 replenish; sleep 1; release_busy copy-a; n=\$(grep -c 'busy-copy-a-' \"\$STUB_CALL_LOG\"); sleep 0.5; echo \"after \$n \$(grep -c 'busy-copy-a-' \"\$STUB_CALL_LOG\")\""
  assert_status 0 || return 1
  assert_log 'rid=kpg-[0-9]*-[0-9a-f]*-busy-copy-a-1-3 ' || return 1
  assert_log 'rid=kpg-[0-9]*-[0-9a-f]*-busy-copy-a-2-3 ' || return 1
  refute_log 'busy-copy-a-3-'
  # Nothing more is sent once the hold is released.
  [[ "${lines[${#lines[@]}-1]}" =~ ^after\ ([0-9]+)\ ([0-9]+)$ ]] || return 1
  assert_eq "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}"
}

@test "hold_busy replenish: release stops each loop's request in flight" {
  scn "trap scn_cleanup EXIT; gw_open ctx-a; hold_busy copy-a 6 replenish; stub-held 6; release_busy copy-a; stub-held 6 -busy-"
  assert_status 0 || return 1
  assert_output_has "holding 6 replenishing request loops on copy-a" || return 1
  assert_output_lacks "alive "
}

@test "hold_busy: a mode other than replenish is refused" {
  scn "trap scn_cleanup EXIT; gw_open ctx-a; hold_busy copy-a 2 forever"
  assert_status 1 || return 1
  assert_output_has "usage: hold_busy <copy> <n> [replenish]"
}

@test "a batch-headroom run stops unless the batch-headroom policy as shipped is in effect" {
  demo
  in_effect provider-burst '{"rules":[{"name":"r"}]}'
  scenario
  assert_status 1 || return 1
  assert_output_has "In effect now: provider-burst" || return 1
  assert_output_has "the batch-headroom policy as shipped (policy batch-headroom, spec sha256 " || return 1
  assert_output_has "git checkout -- demos/batch-headroom/policies/batch-headroom.yaml, then: just demo batch-headroom policy-apply" || return 1
  refute_log "port-forward"
}

@test "the pinned batch-headroom spec hash is the hash of the shipped spec fixture" {
  local pinned
  pinned="$(bash -c "source '$REPO_ROOT/lib/common.sh'; source '$REPO_ROOT/lib/policy.sh'; source '$REPO_ROOT/lib/scenario_run.sh'; printf '%s' \"\$SCN_BATCH_SPEC_SHA256\"")" || return 1
  [ -n "$pinned" ] || return 1
  assert_eq "$pinned" "$(jq -cS . "$BH_FIXTURE" | shasum -a 256 | cut -d' ' -f1)"
}

@test "the shipped spec fixture is the spec of policies/batch-headroom.yaml as kubectl reads it" {
  local k parsed
  k="$(command -v kubectl)" || { echo "kubectl is needed to read policies/batch-headroom.yaml" >&2; return 1; }
  parsed="$("$k" annotate --local -f "$DEMO_SRC/policies/batch-headroom.yaml" -o json kinference-playground-parse- | jq -cS '.spec')" || return 1
  assert_eq "$(jq -cS . "$BH_FIXTURE")" "$parsed"
}

@test "the batch-headroom policy marks batch work by tenant and never matches on qos" {
  assert_eq '["batch-jobs","batch-interactive"]' "$(jq -c '[.rules[].matches[].tenant]' "$BH_FIXTURE")" || return 1
  assert_eq 0 "$(jq '[.. | objects | keys[] | select(test("qos"; "i"))] | length' "$BH_FIXTURE")" || return 1
  assert_eq '["queuedPrompts"]' "$(jq -c '[.rules[].route.exclude[]?.drop | keys[] | select(. != "backend")]' "$BH_FIXTURE")"
}

@test "README states QoS is cluster-wide in alpha.8" {
  local limits n
  limits="$(awk '/^## / { on = ($0 ~ /[Ll]imits/) } on' "$README")"
  [ -n "$limits" ] || { echo "the batch-headroom README has no limits section" >&2; return 1; }
  # Sentences end at a period followed by a space ("alpha.8" and
  # "extension.qos" do not end one).
  n="$(printf '%s\n' "$limits" | tr '\n' ' ' | awk '{ gsub(/\. /, ".\n"); print }' | grep -ci 'qos')" || return 1
  assert_eq 1 "$n" || return 1
  printf '%s\n' "$limits" | tr '\n' ' ' | grep -qF "QoS is cluster-wide in alpha.8 (the chart's \`extension.qos\` value), not per request, so the demo marks batch work by tenant." ||
    { echo "the limits section does not state that QoS is cluster-wide in alpha.8" >&2; return 1; }
}

@test "the batch-headroom README names every recipe, is a teaching demo and says timings are simulated" {
  local recipes r
  recipes="$(awk '/^[a-z][a-z-]*( [A-Z]+=[^:]*)?:/ { sub(/[ :].*/, ""); print }' "$DEMO_SRC/Justfile")"
  [ -n "$recipes" ] || { echo "no recipes found in $DEMO_SRC/Justfile" >&2; return 1; }
  for r in $recipes; do
    grep -qF "just demo batch-headroom $r" "$README" ||
      { echo "the batch-headroom README does not name: just demo batch-headroom $r" >&2; return 1; }
  done
  grep -qF '**Timings are simulated.**' "$README" || return 1
  grep -qF 'This is a teaching demo, not a deployment blueprint.' "$README" || return 1
  grep -qF '](../routing-policy/PRODUCTION-NOTES.md)' "$README" || return 1
  refute_file "$DEMO_SRC/PRODUCTION-NOTES.md" || return 1
  grep -qF "Kinference reported: \"$REFUSAL\"" "$README" || return 1
  grep -qF 'not a latency guarantee, QoS scheduling, or protection of interactive performance' "$README"
}

@test "just run with an unknown scenario lists batch-headroom before reading any config" {
  command -v just > /dev/null || skip "just is not installed"
  run just --justfile "$DEMO_SRC/Justfile" --working-directory "$DEMO_SRC" run no-such
  assert_status 1 || return 1
  assert_output_has "unknown scenario 'no-such'; the scenarios are: batch-headroom" || return 1
}

@test "the batch-headroom additions recipes say it has none" {
  command -v just > /dev/null || skip "just is not installed"
  run just --justfile "$DEMO_SRC/Justfile" --working-directory "$DEMO_SRC" additions-install
  assert_status 0 || return 1
  assert_output_has "batch-headroom has no additions" || return 1
  run just --justfile "$DEMO_SRC/Justfile" --working-directory "$DEMO_SRC" additions-remove
  assert_status 0 || return 1
  assert_output_has "batch-headroom has no additions" || return 1
}
