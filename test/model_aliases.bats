load model_aliases_helpers

# The model-aliases demo (demos/model-aliases): its scenario run against the
# stubs, its additions and its demo files. Every assertion stands on its own
# line and uses a failing helper (see test/helpers.bash).

@test "alias chat served by alias-x is pass" {
  demo
  aliases_cluster
  scenario
  assert_output_has "[pass] step 1: expected alias-x; got alias-x (HTTP 200); per the policy: " || return 1
  assert_output_has "$STEP1_CHECK: pass" || return 1
  assert_log "curl POST http://$GW rid=$RID-step-1 tenant=alias-app " || return 1
  assert_eq chat "$(gw_data 1 | jq -r .model)" || return 1
  assert_output_has "preconditions: alias-x idle before=settled, alias-y idle before=settled, alias-x idle after=settled, alias-y idle after=settled, alias pods unchanged=settled" || return 1
  assert_all_dead
}

@test "alias chat served by alias-y is fail" {
  demo
  aliases_cluster
  gw_served 1 "$POD_Y" sim-alias-y
  scenario
  assert_status 1 || return 1
  assert_output_has "[fail] step 1: expected alias-x; got alias-y (HTTP 200); the policy intended: " || return 1
  assert_output_has "$STEP1_CHECK: fail" || return 1
}

@test "alias chat served with no destination header is inconclusive" {
  demo
  aliases_cluster
  gw_reply 1 "HTTP/1.1 200 OK"
  scenario
  assert_status 1 || return 1
  assert_output_has "[inconclusive] step 1: expected alias-x; got unknown (HTTP 200)" || return 1
  assert_output_has "$STEP1_CHECK: inconclusive" || return 1
}

@test "upstream name served by alias-x is pass" {
  demo
  aliases_cluster
  scenario
  assert_output_has "[pass] step 2: expected alias-x; got alias-x (HTTP 200); per the policy: " || return 1
  assert_output_has "$STEP2_CHECK: pass" || return 1
  assert_eq sim-alias-x "$(gw_data 2 | jq -r .model)" || return 1
}

@test "shared alias served by either is pass" {
  demo
  aliases_cluster
  scenario
  assert_status 0 || return 1
  assert_eq chat-shared "$(gw_data 3 | jq -r .model)" || return 1
  assert_output_has "[pass] step 3: expected alias-x or alias-y (both declare chat-shared); got alias-y (HTTP 200); per the policy: " || return 1
  assert_output_has "$STEP3_CHECK: pass" || return 1
  assert_output_has "observation (not scored): model-aliases step 3: which declaring worker set served chat-shared: alias-y; either passes, and one request says nothing about how requests split" || return 1
  rm -f "$STUB_FIXTURES"/*/*.calls
  : > "$STUB_CALL_LOG"
  gw_served 3 "$POD_X" sim-alias-x
  scenario
  assert_status 0 || return 1
  assert_output_has "[pass] step 3: expected alias-x or alias-y (both declare chat-shared); got alias-x (HTTP 200); per the policy: " || return 1
  assert_output_has "$STEP3_CHECK: pass" || return 1
  assert_output_has "which declaring worker set served chat-shared: alias-x;" || return 1
}

@test "shared alias served by a base copy is fail" {
  demo
  aliases_cluster
  copy_pod copy-a "$POD_A" "$IP_A"
  gw_served 3 "$POD_A" sim-model
  scenario
  assert_status 1 || return 1
  assert_output_has "[fail] step 3: expected alias-x or alias-y (both declare chat-shared); got copy-a (HTTP 200)" || return 1
  assert_output_has "$STEP3_CHECK: fail" || return 1
}

@test "unknown model 503 with Kinference text is pass" {
  demo
  aliases_cluster
  scenario
  assert_status 0 || return 1
  assert_eq no-such-model "$(gw_data 4 | jq -r .model)" || return 1
  assert_output_has "[pass] step 4: expected HTTP 503 with Kinference's no-workers text; got none (HTTP 503); Kinference reported: $NO_WORKERS (per the policy: " || return 1
  assert_output_has "$STEP4_CHECK: pass" || return 1
  assert_output_has "result: all 4 required check(s) passed" || return 1
}

@test "unknown model 503 without Kinference's text is inconclusive, and served is fail" {
  demo
  aliases_cluster
  gw_503 4 "no healthy upstream"
  scenario
  assert_status 1 || return 1
  assert_output_has "[inconclusive] step 4: expected HTTP 503 with Kinference's no-workers text; got unknown (HTTP 503)" || return 1
  assert_output_has "$STEP4_CHECK: inconclusive" || return 1
  assert_output_lacks "Kinference reported: no healthy upstream" || return 1
  rm -f "$STUB_FIXTURES"/*/*.calls
  : > "$STUB_CALL_LOG"
  rm -f "$(curl_key POST "$GW").4"
  gw_served 4 "$POD_X" sim-alias-x
  scenario
  assert_status 1 || return 1
  assert_output_has "[fail] step 4: expected HTTP 503 with Kinference's no-workers text; got alias-x (HTTP 200)" || return 1
  assert_output_has "$STEP4_CHECK: fail" || return 1
}

@test "response model field naming the engine is a finding, not a failure" {
  demo
  aliases_cluster
  scenario
  assert_status 0 || return 1
  assert_output_has "capability finding: model-aliases step 1: the response's model field, for a request by the alias chat: names the upstream model sim-alias-x, not the alias chat" || return 1
  assert_output_has "capability finding: model-aliases step 3: the response's model field, for a request by the alias chat-shared: names the upstream model sim-alias-y, not the alias chat-shared" || return 1
  assert_output_has "result: all 4 required check(s) passed (findings are reported, never scored)" || return 1
  rm -f "$STUB_FIXTURES"/*/*.calls
  : > "$STUB_CALL_LOG"
  gw_served 1 "$POD_X" chat
  scenario
  assert_status 0 || return 1
  assert_output_has "capability finding: model-aliases step 1: the response's model field, for a request by the alias chat: names the alias chat it was asked for" || return 1
}

@test "a step whose alias pods changed around the request is inconclusive" {
  demo
  aliases_cluster
  # Step 1 reads alias-x's pods before its idle wait, in it, after the
  # request and last for membership: from the 4th read on, a new pod.
  local k="get pods -n kpg -l app.kubernetes.io/name=alias-x -o json" i
  for i in 1 2 3; do
    reply_nth "$i" kubectl "$k" "$(jq -n --arg n "$POD_X" --arg ip "$IP_X" '{items: [{metadata: {name: $n, uid: "uid-old"},
      status: {podIP: $ip, containerStatuses: [{restartCount: 0}]}}]}')"
  done
  scenario
  assert_status 1 || return 1
  assert_output_has "alias pods unchanged=changed" || return 1
  assert_output_has "[inconclusive] step 1: expected alias-x; got alias-x (HTTP 200); the policy intended: the preconditions did not hold" || return 1
  assert_output_has "$STEP1_CHECK: inconclusive" || return 1
}

@test "a step whose alias simulator was not idle is inconclusive" {
  demo
  aliases_cluster
  answer GET 127.0.0.1:41005/metrics 'vllm:num_requests_waiting{model_name="sim-alias-y"} 0
vllm:num_requests_running{model_name="sim-alias-y"} 1'
  scenario
  assert_status 1 || return 1
  assert_output_has "alias-y idle before=timeout" || return 1
  assert_output_has "$STEP1_CHECK: inconclusive" || return 1
}

@test "the worker sets' status aliases are shown as Kinference's" {
  demo
  aliases_cluster
  scenario
  assert_output_has "worker set alias-x: Kinference reported: status.models upstream sim-alias-x, aliases chat, chat-shared" || return 1
  assert_output_has "worker set alias-y: Kinference reported: status.models upstream sim-alias-y, aliases chat-shared" || return 1
}

@test "a model-aliases run stops, naming policy-detach, while a policy is attached" {
  demo
  aliases_cluster
  pool sensitive-local
  scenario
  assert_status 1 || return 1
  assert_output_has "In effect now: kinference.buoyant.io/InferencePolicy/sensitive-local" || return 1
  assert_output_has "just demo model-aliases policy-detach" || return 1
  assert_output_has "it never detaches another demo's policy itself" || return 1
  refute_log "port-forward" || return 1
  refute_log " patch "
}

@test "a model-aliases run stops, naming additions-install, without its additions" {
  demo
  aliases_cluster
  reply kubectl "get deployments.apps alias-y -n kpg --ignore-not-found -o name" ""
  scenario
  assert_status 1 || return 1
  assert_output_has "deployments.apps/kpg/alias-y: not in the cluster" || return 1
  assert_output_has "just demo model-aliases additions-install" || return 1
  refute_log "port-forward"
}

@test "just run with an unknown scenario lists model-aliases before reading any config" {
  command -v just > /dev/null || skip "just is not installed"
  run just --justfile "$DEMO_SRC/Justfile" --working-directory "$DEMO_SRC" run no-such
  assert_status 1 || return 1
  assert_output_has "unknown scenario 'no-such'; the scenarios are: model-aliases" || return 1
}

@test "the additions hold the fixed names, in NAMESPACE, labelled and with sleep mode" {
  local sims="$DEMO_SRC/additions/10-sims.yaml.tmpl" ws="$DEMO_SRC/additions/20-workersets.yaml.tmpl" s
  assert_file "$sims" || return 1
  assert_file "$ws" || return 1
  refute_file "$DEMO_SRC/policies" || return 1
  [ "$(grep -c '^  namespace: \${NAMESPACE}$' "$sims")" = 4 ] || return 1
  [ "$(grep -c '^  namespace: ' "$sims")" = 4 ] || return 1
  [ "$(grep -c '^  namespace: \${NAMESPACE}$' "$ws")" = 2 ] || return 1
  [ "$(grep -c 'app.kubernetes.io/component: model-server-copy' "$sims")" -ge 6 ] || return 1
  [ "$(grep -c -- '- --enable-sleep-mode' "$sims")" = 2 ] || return 1
  [ "$(grep -c 'name: VLLM_SERVER_DEV_MODE, value: "1"' "$sims")" = 2 ] || return 1
  for s in x y; do
    grep -qF -- "- --model=sim-alias-$s" "$sims" || return 1
    grep -qF -- "- --zmq-topic=kv@\$(POD_IP):5557@sim-alias-$s" "$sims" || return 1
  done
  grep -qxF '    - {name: sim-alias-x, aliases: [chat, chat-shared]}' "$ws" || return 1
  grep -qxF '    - {name: sim-alias-y, aliases: [chat-shared]}' "$ws" || return 1
}
