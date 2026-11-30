# Shared setup for the cheaper-model tests: the demo's simple-prompts
# scenario and the library pieces it adds (lib/scenario_cheaper.sh), run
# against the scenario stubs. A cluster here behaves as a run on the pinned
# stack does: the demo's additions installed (small-a serving
# sim-model-small), the cheaper-model policy attached, and the decisions and
# predictions such a run records.
load scenario_helpers

DEMO_SRC="$REPO_ROOT/demos/cheaper-model"
SCRIPT="$DEMO_SRC/scenarios/simple-prompts.sh"
README="$DEMO_SRC/README.md"
POOL_RES=inferencepools.kinference.buoyant.io
POLICY_RES=inferencepolicies.kinference.buoyant.io
IWS_RES=inferenceworkersets.kinference.buoyant.io
POLICY_FIXTURE="$REPO_ROOT/test/fixtures/cheaper-model-policy.spec.json"
POD_S=small-a-5ccd495b79-bt7ft
IP_S=10.244.0.20
# The clock and the "random" bytes come from test/stubs/fixed.
NOW=2026-11-25T03:09:30Z
RID=kpg-1795576128-ab12cd34

# demo: a scratch demo directory named cheaper-model (the additions' owner
# tag is the directory's name), with config.local.env for the existing
# provider, the real pins.env, the demo's additions and its policies.
demo() {
  DEMO="$WORK/cheaper-model"
  mkdir -p "$DEMO/.state/bin"
  ln -s "$DEMO_SRC/additions" "$DEMO/additions"
  ln -s "$DEMO_SRC/policies" "$DEMO/policies"
  ln -s "$REPO_ROOT/base/pins.env" "$DEMO/pins.env"
  printf 'PROVIDER=existing\nKUBE_CONTEXT=ctx-a\nGATEWAY_LOCAL_PORT=%s\nNAMESPACE=kpg\n' "$GW_PORT" > "$DEMO/config.local.env"
}

# attached <name> <spec-fixture>: the pool, with the base destinations and
# small-a, ResolvedRefs at its generation and its policyRef naming <name>;
# the policy, with that spec, Accepted and referenced by the pool.
attached() {
  local pool
  pool="$(jq -n --arg n "$1" '{metadata: {name: "inference-pool", generation: 3},
    spec: {destinations: [{kind: "InferenceWorkerSet", name: "copy-a"}, {kind: "InferenceWorkerSet", name: "copy-b"},
      {kind: "InferenceProvider", name: "provider-standin", namespace: "kpg-provider"},
      {kind: "InferenceWorkerSet", name: "small-a"}],
      policyRef: {group: "kinference.buoyant.io", kind: "InferencePolicy", name: $n}},
    status: {conditions: [{type: "ResolvedRefs", status: "True", observedGeneration: 3}]}}')"
  reply kubectl "get $POOL_RES inference-pool -n kpg -o json" "$pool"
  reply kubectl "get $POOL_RES inference-pool -n kpg --ignore-not-found -o json" "$pool"
  reply kubectl "get $POLICY_RES $1 -n kpg --ignore-not-found -o json" "$(jq -n --arg n "$1" --argjson s "$(cat "$2")" \
    '{metadata: {name: $n, generation: 1}, spec: $s,
      status: {referencedBy: ["inference-pool"], conditions: [{type: "Accepted", status: "True", observedGeneration: 1}]}}')"
}

# installed: the demo's additions are installed, recorded and tagged
# cheaper-model (what additions_present reads).
installed() {
  local entries e owners=""
  reply kubectl "apply --dry-run=client -f - -o name" "$(printf '%s\n' service/small-a deployment.apps/small-a \
    inferenceworkerset.kinference.buoyant.io/small-a)"
  reply kubectl "get crd -o json" "$(jq -nc --arg n "$IWS_RES" '{items: [{metadata: {name: $n},
    spec: {group: "kinference.buoyant.io", scope: "Namespaced", names: {kind: "InferenceWorkerSet"}}}]}')"
  entries="$(printf '%s\n' namespace/kpg services/kpg/small-a deployments.apps/kpg/small-a "$IWS_RES/kpg/small-a" \
    pool-destination/cheaper-model/small-a)"
  while read -r e; do
    [ "$e" = namespace/kpg ] || owners+="$e cheaper-model"$'\n'
  done <<<"$entries"
  reply kubectl "get configmap kinference-playground-owned -n kpg --ignore-not-found -o json" "$(jq -n --arg e "$entries"$'\n' \
    --arg o "$owners" '{metadata: {name: "kinference-playground-owned",
      labels: {"app.kubernetes.io/managed-by": "kinference-playground"}}, data: {entries: $e, owners: $o}}')"
  reply kubectl "get services small-a -n kpg --ignore-not-found -o name" "service/small-a"
  reply kubectl "get deployments.apps small-a -n kpg --ignore-not-found -o name" "deployment.apps/small-a"
  reply kubectl "get $IWS_RES small-a -n kpg --ignore-not-found -o name" "inferenceworkerset.kinference.buoyant.io/small-a"
  reply kubectl "get $IWS_RES small-a -n kpg --ignore-not-found -o json" '{"metadata": {"name": "small-a", "generation": 1},
    "spec": {"models": [{"name": "sim-model-small"}]},
    "status": {"conditions": [{"type": "Ready", "status": "True", "observedGeneration": 1}],
      "models": [{"upstreamName": "sim-model-small"}]}}'
}

# running_pod <sim> <pod> <ip>: the simulator's one pod, running since before NOW.
running_pod() {
  reply kubectl "get pods -n kpg -l app.kubernetes.io/name=$1 -o json" \
    "$(jq -n --arg n "$2" --arg ip "$3" '{items: [{metadata: {name: $n, uid: ("uid-" + $n)},
      status: {podIP: $ip, containerStatuses: [{restartCount: 0, state: {running: {startedAt: "2026-11-25T01:00:00Z"}}}]}}]}')"
}

# gw_reply <n> <status-line> [header-line]...: the n-th gateway request's headers.
gw_reply() {
  local f n="$1"
  f="$(curl_key POST "$GW").$n.headers"
  shift
  printf '%s\r\n' "$@" > "$f"
  printf '\r\n' >> "$f"
}

# gw_served <n> <pod> <model>: the n-th gateway request is served by <pod>,
# its stream naming <model>.
gw_served() {
  gw_reply "$1" "HTTP/1.1 200 OK" "content-type: text/event-stream" "x-inference-pod: $2" "x-inference-namespace: kpg"
  printf 'data: {"id":"c1","model":"%s","object":"chat.completion.chunk","choices":[{"index":0,"delta":{"content":"x"}}]}\n\ndata: [DONE]\n\n' \
    "$3" > "$(curl_key POST "$GW").$1"
}

# gw_data <n>: the request body the n-th gateway request sent.
gw_data() {
  grep "^curl POST http://$GW rid=" "$STUB_CALL_LOG" | sed -n "${1}p" | sed 's/.* data=//'
}

# idle_sim_metrics: each simulator's own /metrics, idle, on every read.
idle_sim_metrics() {
  local p
  for p in 41001 41002 41006; do
    answer GET "127.0.0.1:$p/metrics" 'vllm:num_requests_waiting{model_name="m"} 0
vllm:num_requests_running{model_name="m"} 0'
  done
}

# Kinference's admin /metrics, built from these values (kpage writes them):
# the queue means of copy-a, copy-b and small-a, the rule matches
# (simple-consider-cheaper), the index's blocks, the picks, and each
# simulator's kinference_predicted_ttft_ms count and sum.
QA=0 QB=0 QS=0 MS=0 BLOCKS=0 PK=0 NA=0 NB=0 NS=0 TA=0 TB=0 TS=0

# kpage <n>...: the n-th admin reads get the page for the values above; n
# "default" is every read with no n-th answer.
kpage() {
  local n body
  body="kinference_worker_queued_prompts_mean30s{model=\"sim-model\",worker=\"$IP_A:8000\"} $QA
kinference_worker_queued_prompts_mean30s{model=\"sim-model\",worker=\"$IP_B:8000\"} $QB
kinference_worker_queued_prompts_mean30s{model=\"sim-model-small\",worker=\"$IP_S:8000\"} $QS
kinference_policy_rule_matches_total{rule=\"simple-consider-cheaper\"} $MS
kinference_index_blocks $BLOCKS
kinference_picks_total{api=\"chat_completions\",outcome=\"ok\"} $PK
kinference_predicted_ttft_ms_sum{model=\"sim-model\",worker=\"$IP_A:8000\"} $TA
kinference_predicted_ttft_ms_count{model=\"sim-model\",worker=\"$IP_A:8000\"} $NA
kinference_predicted_ttft_ms_sum{model=\"sim-model\",worker=\"$IP_B:8000\"} $TB
kinference_predicted_ttft_ms_count{model=\"sim-model\",worker=\"$IP_B:8000\"} $NB
kinference_predicted_ttft_ms_sum{model=\"sim-model-small\",worker=\"$IP_S:8000\"} $TS
kinference_predicted_ttft_ms_count{model=\"sim-model-small\",worker=\"$IP_S:8000\"} $NS"
  for n in "$@"; do
    if [ "$n" = default ]; then answer GET 127.0.0.1:49001/metrics "$body"; else answer GET 127.0.0.1:49001/metrics "$body" "$n"; fi
  done
}

# cheap_pods: the three simulators' pods, running since before NOW, and the
# playground simulators gw_open forwards.
cheap_pods() {
  simulators copy-a copy-b small-a
  running_pod copy-a "$POD_A" "$IP_A"
  running_pod copy-b "$POD_B" "$IP_B"
  running_pod small-a "$POD_S" "$IP_S"
  idle_sim_metrics
}

# resettable: each simulator sleeps and wakes, and reads awake after
# (reset_caches); the index is empty (BLOCKS in the admin page).
resettable() {
  local p
  for p in 41001 41002 41006; do
    answer POST "127.0.0.1:$p/sleep" ""
    answer POST "127.0.0.1:$p/wake_up" ""
    answer GET "127.0.0.1:$p/is_sleeping" '{"is_sleeping":false}'
  done
}

# assert_all_dead: no port-forward or held request outlived the scenario.
assert_all_dead() {
  all_dead "$STUB_PF_PIDS" || return 1
  if [ -s "$STUB_HOLD_PIDS" ]; then all_dead "$STUB_HOLD_PIDS"; fi
}

# run_script <script>: run a scenario against the stubs, every wait cut to one read.
run_script() {
  run env PATH="$REPO_ROOT/test/stubs/fixed:$REPO_ROOT/test/stubs/scenario:/usr/bin:/bin" INSTALL_DEMO_DIR="$DEMO" \
    SCN_IDLE_TIMEOUT=0 SCN_BUSY_SETTLE_TIMEOUT=0 SCN_BELOW_SETTLE_TIMEOUT=0 SCN_PROVIDER_LOG_SECONDS=0 \
    SCN_INDEX_REFRESH_SECONDS=0 bash "$1" ctx-a
}

# Admin reads: read 1 is reset_caches' index check. Then each step makes 14
# (three idle waits of two reads, the snapshots around the request, three
# idle re-reads of two): step n's snapshots are reads 14n - 6 and 14n - 5.
step_before() { echo $(( 14 * $1 - 6 )); }
step_after() { echo $(( 14 * $1 - 5 )); }

# simple_cluster: the cheaper-model policy attached, every simulator idle on
# every read, caches resettable, and the three requests served and predicted
# as a run on these pins does: small-a for steps 1 and 2 (the rule matched,
# so all three simulators were candidates), a standard copy for step 3 (no
# rule matched; only the copies were candidates).
simple_cluster() {
  attached cheaper-model "$POLICY_FIXTURE"
  installed
  cheap_pods
  resettable
  kpage default
  PK=1 MS=1 NA=1 NB=1 NS=1 TA=401.2 TB=401.2 TS=200 kpage "$(step_after 1)"
  PK=1 MS=1 NA=1 NB=1 NS=1 TA=458.3 TB=458.3 TS=200 kpage "$(step_after 2)"
  PK=1 NA=1 NB=1 TA=458.3 TB=458.3 kpage "$(step_after 3)"
  gw_served 1 "$POD_S" sim-model-small
  gw_served 2 "$POD_S" sim-model-small
  gw_served 3 "$POD_A" sim-model
}

STEP1="required check: cheaper-model simple-prompts step 1: a short cheap-app request for sim-model is served by small-a (sim-model-small)"
STEP2="required check: cheaper-model simple-prompts step 2: a multi-turn cheap-app conversation for sim-model is served by small-a (sim-model-small)"
STEP3="required check: cheaper-model simple-prompts step 3: the same kind of conversation from tenant research keeps sim-model on a standard copy"
