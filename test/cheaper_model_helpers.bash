# Shared setup for the cheaper-model tests: the demo's two scenarios and the
# library pieces they add (lib/scenario_budget.sh), run against the scenario
# stubs. A cluster here behaves as a recorded run on the pinned stack
# (Kinference 0.1.0-alpha.8, the pinned simulator) did: the demo's
# additions installed (small-a serving sim-model-small), the size policy or
# the budget policy attached, and the decisions that run recorded.
load scenario_helpers

DEMO_SRC="$REPO_ROOT/demos/cheaper-model"
SIZE_SCRIPT="$DEMO_SRC/scenarios/size.sh"
BUDGET_SCRIPT="$DEMO_SRC/scenarios/budget.sh"
README="$DEMO_SRC/README.md"
POOL_RES=inferencepools.kinference.buoyant.io
POLICY_RES=inferencepolicies.kinference.buoyant.io
IWS_RES=inferenceworkersets.kinference.buoyant.io
SIZE_FIXTURE="$REPO_ROOT/test/fixtures/cheaper-model-size-policy.spec.json"
BUDGET_FIXTURE="$REPO_ROOT/test/fixtures/cheaper-model-budget-policy.spec.json"
POD_S=small-a-5ccd495b79-bt7ft
IP_S=10.244.0.20
# A small-a pod from before a restart: Kinference keeps its series.
IP_STALE=10.244.0.19
# The clock and the "random" bytes come from test/stubs/fixed.
NOW=2026-11-25T03:09:30Z
RID=kpg-1795576128-ab12cd34
MARK=kpg-mark-0123456789abcdef0123456789abcdef
RULE=within-budget
REFUSAL='every candidate was excluded by rule `within-budget` (onEmpty: Reject)'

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

# sim_log <pod> <line>...: that simulator's log since NOW.
sim_log() {
  local pod="$1"
  shift
  reply kubectl "logs -n kpg pod/$pod --since-time=$NOW" "$(printf '%s\n' "$@")"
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

# gw_refused <n>: the n-th gateway request is refused by the budget rule.
gw_refused() {
  gw_reply "$1" "HTTP/1.1 403 Forbidden" "content-length: ${#REFUSAL}"
  printf '%s' "$REFUSAL" > "$(curl_key POST "$GW").$1"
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
# the queue means of copy-a, copy-b and small-a; picks (ok and no_workers);
# each worker's kinference_predicted_ttft_ms count and sum; the decision
# outcomes (chosen, rejected_on_empty); the rule matches (small-requests,
# standard, within-budget).
reset_vals() { QA=0 QB=0 QS=0 PK=20 NW=0 CA=10 SA=4000 CB=10 SB=4000 CS=5 SS=2000 CH=20 RJ=0 MS=0 MT=0 MW=0; }
reset_vals

# kpage <n>...: the n-th admin reads get the page for the values above; n
# "default" is every read with no n-th answer.
kpage() {
  local n body
  body="kinference_worker_queued_prompts_mean30s{model=\"sim-model\",worker=\"$IP_A:8000\"} $QA
kinference_worker_queued_prompts_mean30s{model=\"sim-model\",worker=\"$IP_B:8000\"} $QB
kinference_worker_queued_prompts_mean30s{model=\"sim-model-small\",worker=\"$IP_S:8000\"} $QS
kinference_picks_total{api=\"chat_completions\",outcome=\"ok\"} $PK
kinference_picks_total{api=\"chat_completions\",outcome=\"no_workers\"} $NW
kinference_predicted_ttft_ms_sum{model=\"sim-model\",worker=\"$IP_A:8000\"} $SA
kinference_predicted_ttft_ms_count{model=\"sim-model\",worker=\"$IP_A:8000\"} $CA
kinference_predicted_ttft_ms_sum{model=\"sim-model\",worker=\"$IP_B:8000\"} $SB
kinference_predicted_ttft_ms_count{model=\"sim-model\",worker=\"$IP_B:8000\"} $CB
kinference_predicted_ttft_ms_sum{model=\"sim-model-small\",worker=\"$IP_STALE:8000\"} 2006
kinference_predicted_ttft_ms_count{model=\"sim-model-small\",worker=\"$IP_STALE:8000\"} 5
kinference_predicted_ttft_ms_sum{model=\"sim-model-small\",worker=\"$IP_S:8000\"} $SS
kinference_predicted_ttft_ms_count{model=\"sim-model-small\",worker=\"$IP_S:8000\"} $CS
kinference_policy_decisions_total{outcome=\"chosen\"} $CH
kinference_policy_decisions_total{outcome=\"rejected_on_empty\"} $RJ
kinference_policy_rule_matches_total{rule=\"small-requests\"} $MS
kinference_policy_rule_matches_total{rule=\"standard\"} $MT
kinference_policy_rule_matches_total{rule=\"within-budget\"} $MW"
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

# obs_event <request-id> <predicted-ms> <workerset>: one observation event
# line as Kinference logs it (JSON, at debug level).
obs_event() {
  printf '{"timestamp":"2026-11-25T03:09:40Z","level":"DEBUG","message":"first token observed","req":"%s","model":"m","workerset":"%s","predicted_ms":%s,"tie_tolerance_ms":0.0}\n' "$1" "$3" "$2"
}

# kinference_log <line>...: Kinference's log since NOW.
kinference_log() {
  reply kubectl "logs -n kpg deploy/kinference --since-time=$NOW" "$(printf '%s\n' "$@")"
}

# assert_all_dead: no port-forward or held request outlived the scenario.
assert_all_dead() {
  all_dead "$STUB_PF_PIDS" || return 1
  if [ -s "$STUB_HOLD_PIDS" ]; then all_dead "$STUB_HOLD_PIDS"; fi
}

# line_of <pattern>: the call log's first line number matching <pattern>.
line_of() { grep -n -e "$1" "$STUB_CALL_LOG" | head -n 1 | cut -d: -f1; }

# run_script <script>: run a scenario against the stubs, every wait cut to one read.
run_script() {
  run env PATH="$REPO_ROOT/test/stubs/fixed:$REPO_ROOT/test/stubs/scenario:/usr/bin:/bin" INSTALL_DEMO_DIR="$DEMO" \
    SCN_IDLE_TIMEOUT=0 SCN_BUSY_SETTLE_TIMEOUT=0 SCN_BELOW_SETTLE_TIMEOUT=0 SCN_PROVIDER_LOG_SECONDS=0 \
    bash "$1" ctx-a
}

# size_cluster: the size policy attached, every simulator idle on every
# read, and the six requests served as in a recorded run: small-a for steps
# 1, 4 and 6, a standard copy for steps 2, 3 and 5. Each step makes 14 admin
# reads (three idle waits, the snapshots around the request, three idle
# re-reads): reads 7 and 8 are step 1's snapshots.
size_cluster() {
  attached cheaper-model-size "$SIZE_FIXTURE"
  installed
  cheap_pods
  kpage default
  MS=1 kpage 8
  gw_served 1 "$POD_S" sim-model-small
  gw_served 2 "$POD_A" sim-model
  gw_served 3 "$POD_A" sim-model
  gw_served 4 "$POD_S" sim-model-small
  gw_served 5 "$POD_B" sim-model
  gw_served 6 "$POD_S" sim-model-small
}

# Marker ids for budget step 2 (the refusal), one pair per worker.
B2_MARKS() { printf '%s-%s-budget-2-%s' "$MARK" "$1" "$2"; }

# budget_cluster: the budget policy attached, and the three decisions as a
# recorded run made them. The scenario reads Kinference's admin metrics in
# this order: 1-6 the start's idle waits; then per step 6 settle reads, the
# snapshots before and after the request (steps 1, 2, 3: reads 13-14, 27-28,
# 41-42) and 6 re-reads (steps at 7-20, 21-34, 35-48). Step 1: copy-a and
# copy-b held (means 5), small-a idle; predicted 407.742, 407.742 and 400 ms;
# small-a serves. Step 2: small-a held too; 407.742, 407.742 and 406 ms;
# refused naming the rule, no worker's bracketed log holding it. Step 3:
# copy-b released and idle; 407.742, 401.742 and 406 ms; copy-b serves.
budget_cluster() {
  local w p
  attached cheaper-model-budget "$BUDGET_FIXTURE"
  installed
  cheap_pods
  QA=0 QB=0 QS=0; kpage 1 2 3 4 5 6
  QA=5 QB=5; kpage 7 8 9 10 11 12 13
  PK=21 CA=11 SA=4407.742 CB=11 SB=4407.742 CS=6 SS=2400 CH=21 MW=1; kpage 14 15 16 17 18 19 20
  QS=5; kpage 21 22 23 24 25 26 27
  NW=1 CA=12 SA=4815.484 CB=12 SB=4815.484 CS=7 SS=2806 RJ=1; kpage 28 29 30 31 32 33 34
  QB=0; kpage 35 36 37 38 39 40 41
  PK=22 CA=13 SA=5223.226 CB=13 SB=5217.226 CS=8 SS=3212 CH=22 MW=2; kpage 42 43 44 45 46 47 48 default
  # Back to the starting values, so a test's own kpage sets only what it names.
  reset_vals
  gw_served 1 "$POD_S" sim-model-small
  gw_refused 2
  gw_served 3 "$POD_B" sim-model
  for w in copy-a:41001 copy-b:41002 small-a:41006; do
    p="${w#*:}"
    answer POST "127.0.0.1:$p/v1/chat/completions" '{"usage":{"prompt_tokens":4}}'
  done
  sim_log "$POD_A" "	X-Request-Id: $(B2_MARKS before copy-a)" "	X-Request-Id: $(B2_MARKS after copy-a)"
  sim_log "$POD_B" "	X-Request-Id: $(B2_MARKS before copy-b)" "	X-Request-Id: $(B2_MARKS after copy-b)"
  sim_log "$POD_S" "	X-Request-Id: $(B2_MARKS before small-a)" "	X-Request-Id: $(B2_MARKS after small-a)"
  kinference_log "$(obs_event "$RID-budget-1" 400.0 kpg/small-a)" "$(obs_event "$RID-budget-3" 401.742 kpg/copy-b)"
  reply kubectl "get deployments.apps kinference -n kpg --ignore-not-found -o name" "deployment.apps/kinference"
}

SIZE1="required check: cheaper-model size step 1: a short prompt with max_tokens 3 is served by small-a (sim-model-small)"
SIZE2="required check: cheaper-model size step 2: a 110-word prompt with max_tokens 3 keeps sim-model"
SIZE3="required check: cheaper-model size step 3: a short prompt with max_tokens 200 keeps sim-model"
SIZE4="required check: cheaper-model size step 4: max_tokens 49, under the bound of 50, is served by small-a"
SIZE5="required check: cheaper-model size step 5: max_tokens 50, at the bound, keeps sim-model"
SIZE6="required check: cheaper-model size step 6: an 80-word prompt with max_tokens 3 is served by small-a"
BUDGET1="required check: cheaper-model budget step 1: both standard copies busy, small-a idle: small-a, the only candidate within budget, serves the request"
BUDGET2="required check: cheaper-model budget step 2: every candidate busy and over budget: the request is refused naming the rule, and no worker receives it"
BUDGET3="required check: cheaper-model budget step 3: copy-b idle again, copy-a and small-a busy: copy-b, the only candidate within budget, serves the request"
