load scenario_helpers

# wait_idle and provider_saw (lib/scenario_checks.sh). Every assertion stands
# on its own line and uses a failing helper (see test/helpers.bash).

RUNNER="trap scn_cleanup EXIT; gw_open ctx-a"
PROVIDER_PODS="get pods -n kpg-provider -l app.kubernetes.io/name=provider-standin -o json"
PPOD=provider-standin-654899f8c-jrg5z
SINCE=2026-11-25T03:09:30Z
RID=kpg-1795576128-ab12cd34-step-3

# simq <n> <waiting> <running>: the n-th read of copy-a's /metrics.
simq() {
  answer GET 127.0.0.1:41001/metrics "vllm:num_requests_running{model_name=\"sim-model\"} $3
vllm:num_requests_waiting{model_name=\"sim-model\"} $2" "$1"
}

@test "wait_idle: nothing waiting or running on the copy and Kinference's mean 0, twice: settled" {
  simq 1 0 0; simq 2 0 0
  kmetrics 1 0 3; kmetrics 2 0 3
  scn "$RUNNER; wait_idle copy-a 0"
  assert_status 0
  assert_eq settled "${lines[${#lines[@]}-1]}"
}

@test "wait_idle: a mean under the policy threshold is not idle" {
  simq 1 0 0; simq 2 0 0
  kmetrics 1 1.9 0; kmetrics 2 1.7 0
  scn "$RUNNER; wait_idle copy-a 0"
  assert_eq timeout "${lines[${#lines[@]}-1]}"
}

@test "wait_idle: a request still running on the copy is not idle" {
  simq 1 0 1; simq 2 0 1
  kmetrics 1 0 0; kmetrics 2 0 0
  scn "$RUNNER; wait_idle copy-a 0"
  assert_eq timeout "${lines[${#lines[@]}-1]}"
}

@test "wait_idle: idle on one read only is changed; it keeps waiting until a pair is idle" {
  simq 1 0 0; simq 2 1 0
  kmetrics 1 0 0; kmetrics 2 0 0
  scn "$RUNNER; wait_idle copy-a 0"
  assert_eq changed "${lines[${#lines[@]}-1]}"
  rm -f "$STUB_FIXTURES"/curl/*
  # Idle on a pair's second read only is not yet settled either.
  simq 1 0 1; simq 2 0 0
  kmetrics 1 0 0; kmetrics 2 0 0
  scn "$RUNNER; wait_idle copy-a 0"
  assert_eq changed "${lines[${#lines[@]}-1]}"
  rm -f "$STUB_FIXTURES"/curl/*
  simq 1 2 1; simq 2 1 1; simq 3 0 0; simq 4 0 0
  kmetrics 1 1 0; kmetrics 2 0.5 0; kmetrics 3 0 0; kmetrics 4 0 0
  scn "$RUNNER; wait_idle copy-a 60"
  assert_eq settled "${lines[${#lines[@]}-1]}"
}

@test "wait_idle dies when the copy's gauges are missing" {
  answer GET 127.0.0.1:41001/metrics 'vllm:num_requests_waiting{model_name="sim-model"} 0'
  kmetrics 1 0 0
  scn "$RUNNER; wait_idle copy-a 0"
  assert_status 1
  assert_output_has "vllm:num_requests_running"
}

# provider_pod [started]: the stand-in has one pod, running since <started>.
provider_pod() {
  reply kubectl "$PROVIDER_PODS" "$(jq -n --arg n "$PPOD" --arg s "${1:-2026-11-25T01:00:00Z}" \
    '{items: [{metadata: {name: $n}, status: {containerStatuses: [{state: {running: {startedAt: $s}}}]}}]}')"
}
# provider_log <line>...: the pod's log since SINCE.
provider_log() {
  reply kubectl "logs -n kpg-provider pod/$PPOD --since-time=$SINCE" "$(printf '%s\n' "$@")"
}
marker_ok() { answer POST 127.0.0.1:41003/v1/chat/completions '{"usage":{"prompt_tokens":4}}'; }

@test "provider_saw: the marker is in the log and the probe is not: absent" {
  provider_pod; marker_ok
  provider_log "POST /v1/chat/completions" "	X-Request-Id: $RID-marker"
  scn "$RUNNER; provider_saw $RID $SINCE"
  assert_status 0
  assert_eq absent "${lines[${#lines[@]}-1]}"
  assert_log "curl POST http://127\.0\.0\.1:41003/v1/chat/completions rid=$RID-marker "
}

@test "provider_saw: the probe's id in the log: present" {
  provider_pod; marker_ok
  provider_log "	X-Request-Id: $RID" "	X-Request-Id: $RID-marker"
  scn "$RUNNER; provider_saw $RID $SINCE"
  assert_eq present "${lines[${#lines[@]}-1]}"
}

@test "provider_saw: no marker in the log: uncovered, whatever else it holds" {
  provider_pod; marker_ok
  provider_log "	X-Request-Id: someone-else"
  scn "$RUNNER; provider_saw $RID $SINCE"
  assert_eq uncovered "${lines[${#lines[@]}-1]}"
}

@test "provider_saw: the marker request fails: uncovered" {
  provider_pod
  provider_log "	X-Request-Id: $RID-marker"
  scn "$RUNNER; provider_saw $RID $SINCE"
  assert_eq uncovered "${lines[${#lines[@]}-1]}"
}

@test "provider_saw: a container started after the probe: uncovered, and no marker is sent" {
  provider_pod 2026-11-25T03:10:00Z; marker_ok
  provider_log "	X-Request-Id: $RID-marker"
  scn "$RUNNER; provider_saw $RID $SINCE"
  assert_eq uncovered "${lines[${#lines[@]}-1]}"
  refute_log "41003/v1/chat/completions"
}

@test "provider_saw: not exactly one provider pod: uncovered" {
  reply kubectl "$PROVIDER_PODS" '{"items": []}'
  scn "$RUNNER; provider_saw $RID $SINCE"
  assert_eq uncovered "${lines[${#lines[@]}-1]}"
}

@test "provider_saw stops on a since that is not a UTC time" {
  scn "$RUNNER; provider_saw $RID 10m"
  assert_status 1
  assert_output_has "must be a UTC time"
}
