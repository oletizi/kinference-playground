load model_aliases_helpers

# The library pieces the model-aliases demo adds: send with a model, the
# destination of a demo simulator's pod, Kinference's no-workers 503, the
# served:/no-workers: expectations, the response-model finding, the idle
# check after a request, the membership of any simulators, and the
# no-policy precondition. Every assertion stands on its own line and uses a
# failing helper (see test/helpers.bash).

RUNNER="trap scn_cleanup EXIT; gw_open ctx-a"

last() { printf '%s\n' "${lines[${#lines[@]}-1]}"; }

served() { jq -nc --arg d "$1" --arg p "${2:-}" '{id: "s", request_id: "r", status: 200, destination: $d, rule: "", pod: $p, text: ""}'; }
status_only() { jq -nc --argjson s "$1" --arg d "$2" --arg t "${3:-}" '{id: "s", request_id: "r", status: $s, destination: $d, rule: "", pod: "", text: $t}'; }

@test "send: a demo simulator's pod is named by its Deployment; a near miss or another namespace is unknown" {
  simulators alias-x alias-y copy-a copy-b
  answer_headers POST "$GW" "HTTP/1.1 200 OK" "x-inference-pod: $POD_X" "x-inference-namespace: kpg"
  scn "$RUNNER; send s alias-app '$WORK/prompt.txt' chat"
  assert_status 0 || return 1
  assert_eq alias-x "$(last | jq -r .destination)" || return 1
  answer_headers POST "$GW" "HTTP/1.1 200 OK" "x-inference-pod: alias-x-extra-7bf58b57f6-6fs8r" "x-inference-namespace: kpg"
  scn "$RUNNER; send s alias-app '$WORK/prompt.txt' chat"
  assert_eq unknown "$(last | jq -r .destination)" || return 1
  answer_headers POST "$GW" "HTTP/1.1 200 OK" "x-inference-pod: $POD_X" "x-inference-namespace: other"
  scn "$RUNNER; send s alias-app '$WORK/prompt.txt' chat"
  assert_eq unknown "$(last | jq -r .destination)" || return 1
  # A simulator gw_open did not forward is not a destination it knows.
  simulators copy-a copy-b
  answer_headers POST "$GW" "HTTP/1.1 200 OK" "x-inference-pod: $POD_X" "x-inference-namespace: kpg"
  scn "$RUNNER; send s alias-app '$WORK/prompt.txt' chat"
  assert_eq unknown "$(last | jq -r .destination)"
}

@test "send: the model argument goes in the request, and the response's model fields come back" {
  simulators alias-x alias-y copy-a copy-b
  answer_headers POST "$GW" "HTTP/1.1 200 OK" "x-inference-pod: $POD_X" "x-inference-namespace: kpg"
  sse sim-alias-x > "$(curl_key POST "$GW")"
  scn "$RUNNER; send s alias-app '$WORK/prompt.txt' chat"
  assert_status 0 || return 1
  assert_eq chat "$(last | jq -r .model)" || return 1
  assert_eq '["sim-alias-x"]' "$(last | jq -c .models)" || return 1
  assert_eq chat "$(grep "^curl POST http://$GW " "$STUB_CALL_LOG" | sed 's/.* data=//' | jq -r .model)" || return 1
  # Without a model argument, MODEL_NAME, as before.
  scn "$RUNNER; send s alias-app '$WORK/prompt.txt'"
  assert_eq sim-model "$(last | jq -r .model)"
}

@test "send: Kinference's no-workers 503 has no destination and keeps its text; another 503 is unknown" {
  simulators alias-x alias-y copy-a copy-b
  answer_headers POST "$GW" "HTTP/1.1 503 Service Unavailable" "content-length: 38"
  printf '%s' "$NO_WORKERS" > "$(curl_key POST "$GW")"
  scn "$RUNNER; send s alias-app '$WORK/prompt.txt' no-such-model"
  assert_status 0 || return 1
  assert_eq none "$(last | jq -r .destination)" || return 1
  assert_eq "$NO_WORKERS" "$(last | jq -r .text)" || return 1
  assert_eq '[]' "$(last | jq -c .models)" || return 1
  printf '%s' "no healthy upstream" > "$(curl_key POST "$GW")"
  scn "$RUNNER; send s alias-app '$WORK/prompt.txt' no-such-model"
  assert_eq unknown "$(last | jq -r .destination)" || return 1
  assert_eq "" "$(last | jq -r .text)" || return 1
  assert_output_has "does not match Kinference's recorded no-workers shape" || return 1
  assert_output_has "no healthy upstream"
}

@test "check_result served: passes on a listed destination only" {
  scn "check_result served:alias-x '$(served alias-x)' settled"
  assert_eq pass "$output" || return 1
  scn "check_result served:alias-x,alias-y '$(served alias-y)' settled"
  assert_eq pass "$output" || return 1
  scn "check_result served:alias-x '$(served alias-y)' settled"
  assert_eq fail "$output" || return 1
  scn "check_result served:alias-x,alias-y '$(served copy-a)' settled"
  assert_eq fail "$output" || return 1
  scn "check_result served:alias-x '$(served unknown)' settled"
  assert_eq inconclusive "$output" || return 1
  scn "check_result served:alias-x '$(status_only 503 none "$NO_WORKERS")' settled"
  assert_eq fail "$output" || return 1
  scn "check_result served:alias-x '$(served alias-x)' changed"
  assert_eq inconclusive "$output" || return 1
  scn "check_result served: '$(served alias-x)' settled"
  assert_status 1
}

@test "check_result no-workers: passes only on Kinference's 503 naming that model" {
  scn "check_result no-workers:no-such-model '$(status_only 503 none "$NO_WORKERS")' settled"
  assert_eq pass "$output" || return 1
  scn "check_result no-workers:other '$(status_only 503 none "$NO_WORKERS")' settled"
  assert_eq fail "$output" || return 1
  scn "check_result no-workers:no-such-model '$(status_only 503 unknown)' settled"
  assert_eq inconclusive "$output" || return 1
  scn "check_result no-workers:no-such-model '$(served alias-x)' settled"
  assert_eq fail "$output" || return 1
  scn "check_result no-workers:no-such-model '$(status_only 404 unknown)' settled"
  assert_eq fail "$output" || return 1
  scn "check_result no-workers:no-such-model '$(status_only 503 none "$NO_WORKERS")' changed"
  assert_eq inconclusive "$output"
}

@test "report_line: a no-workers 503 is Kinference's words; a 503 without its text cannot be" {
  scn "report_line 4 'HTTP 503' '$(status_only 503 none "$NO_WORKERS")' 'no worker set serves it' kinference"
  assert_status 0 || return 1
  assert_output_has "step 4: expected HTTP 503; got none (HTTP 503); Kinference reported: $NO_WORKERS (per the policy: no worker set serves it)" || return 1
  scn "report_line 4 'HTTP 503' '$(status_only 503 unknown)' '' kinference"
  assert_status 1 || return 1
  assert_output_lacks "Kinference reported:"
}

@test "classify_model_field: what the response's model field names, never scored" {
  scn "classify_model_field chat sim-alias-x '[\"sim-alias-x\"]'"
  assert_eq "names the upstream model sim-alias-x, not the alias chat" "$output" || return 1
  scn "classify_model_field chat sim-alias-x '[\"chat\"]'"
  assert_eq "names the alias chat it was asked for" "$output" || return 1
  scn "classify_model_field chat sim-alias-x '[]'"
  assert_eq "not shown: the response carried no model field" "$output" || return 1
  scn "classify_model_field chat - '[\"sim-alias-y\"]'"
  assert_eq "names sim-alias-y; the serving worker set is not known, so it cannot be compared with an upstream model" "$output" || return 1
  scn "classify_model_field chat sim-alias-x '[\"a\",\"b\"]'"
  assert_eq "names a, b (neither the alias chat nor the upstream model sim-alias-x)" "$output"
}

@test "idle_still: settled only when a read pair right after the request is idle" {
  simulators alias-x alias-y copy-a copy-b
  copy_pod alias-x "$POD_X" "$IP_X"
  copy_pod alias-y "$POD_Y" "$IP_Y"
  idle_sims
  scn "$RUNNER; idle_still alias-x sim-alias-x"
  assert_eq settled "$(last)" || return 1
  rm -f "$STUB_FIXTURES"/*/*.calls
  answer GET 127.0.0.1:41004/metrics 'vllm:num_requests_waiting{model_name="sim-alias-x"} 1
vllm:num_requests_running{model_name="sim-alias-x"} 0' 2
  scn "$RUNNER; idle_still alias-x sim-alias-x"
  assert_eq changed "$(last)" || return 1
  scn "$RUNNER; idle_still copy-z sim-alias-x"
  assert_status 1
}

@test "sims_membership: each simulator's pods, sorted by name; copies_membership is the copies'" {
  simulators alias-x alias-y copy-a copy-b
  copy_pod alias-x "$POD_X" "$IP_X"
  copy_pod alias-y "$POD_Y" "$IP_Y"
  scn "$RUNNER; sims_membership alias-y alias-x"
  assert_eq "[{\"name\":\"$POD_X\",\"uid\":\"uid-$POD_X\",\"restarts\":[0],\"ip\":\"$IP_X\"},{\"name\":\"$POD_Y\",\"uid\":\"uid-$POD_Y\",\"restarts\":[0],\"ip\":\"$IP_Y\"}]" "$(last)" || return 1
  scn "$RUNNER; copies_membership"
  assert_eq "[{\"name\":\"$POD_A\",\"uid\":\"uid-$POD_A\",\"restarts\":[0],\"ip\":\"$IP_A\"},{\"name\":\"$POD_B\",\"uid\":\"uid-$POD_B\",\"restarts\":[0],\"ip\":\"$IP_B\"}]" "$(last)"
}

@test "scn_require_no_policy: passes with no policyRef, dies naming the detach command otherwise" {
  pool
  run env PATH="$REPO_ROOT/test/stubs/scenario:$REPO_ROOT/test/stubs:/usr/bin:/bin" bash -c \
    "source '$REPO_ROOT/lib/common.sh'; source '$REPO_ROOT/lib/policy.sh'; source '$REPO_ROOT/lib/scenario.sh'; source '$REPO_ROOT/lib/findings.sh'; source '$REPO_ROOT/lib/scenario_run.sh'; NAMESPACE=kpg; scn_require_no_policy ctx-a model-aliases"
  assert_status 0 || return 1
  assert_output_has "policy in effect: none (pool inference-pool has no spec.policyRef)" || return 1
  pool provider-burst
  run env PATH="$REPO_ROOT/test/stubs/scenario:$REPO_ROOT/test/stubs:/usr/bin:/bin" bash -c \
    "source '$REPO_ROOT/lib/common.sh'; source '$REPO_ROOT/lib/policy.sh'; source '$REPO_ROOT/lib/scenario.sh'; source '$REPO_ROOT/lib/findings.sh'; source '$REPO_ROOT/lib/scenario_run.sh'; NAMESPACE=kpg; scn_require_no_policy ctx-a model-aliases"
  assert_status 1 || return 1
  assert_output_has "In effect now: kinference.buoyant.io/InferencePolicy/provider-burst" || return 1
  assert_output_has "just demo model-aliases policy-detach" || return 1
  refute_log " patch "
}
