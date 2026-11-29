# Shared setup for the model-aliases tests: the demo's scenario and the
# library pieces it adds, run against the scenario stubs. A cluster here
# behaves as a recorded run on these pins showed (Kinference 0.1.0-alpha.8, the
# pinned simulator): no policy attached, the demo's additions installed, both
# alias simulators idle, chat and sim-alias-x served by alias-x, chat-shared
# by alias-y, and no-such-model refused with Kinference's 503.
load scenario_helpers

DEMO_SRC="$REPO_ROOT/demos/model-aliases"
SCRIPT="$DEMO_SRC/scenarios/model-aliases.sh"
POOL_RES=inferencepools.kinference.buoyant.io
IWS_RES=inferenceworkersets.kinference.buoyant.io
POD_X=alias-x-7bf58b57f6-6fs8r
POD_Y=alias-y-5cf4b68977-r5jlt
IP_X=10.244.0.15
IP_Y=10.244.0.16
# The clock and the "random" bytes come from test/stubs/fixed.
RID=kpg-1795576128-ab12cd34
# Kinference's 503 body for a model no worker set serves, verbatim (38 bytes).
NO_WORKERS='no workers serve model `no-such-model`'

# demo: a scratch demo directory named model-aliases (the additions' owner
# tag is the directory's name), with config.local.env for the existing
# provider, the real pins.env and the demo's additions.
demo() {
  DEMO="$WORK/model-aliases"
  mkdir -p "$DEMO/.state/bin"
  ln -s "$DEMO_SRC/additions" "$DEMO/additions"
  ln -s "$REPO_ROOT/base/pins.env" "$DEMO/pins.env"
  printf 'PROVIDER=existing\nKUBE_CONTEXT=ctx-a\nGATEWAY_LOCAL_PORT=%s\nNAMESPACE=kpg\n' "$GW_PORT" > "$DEMO/config.local.env"
}

# pool [policy-name]: the pool with the base and the alias destinations,
# ResolvedRefs at its generation; with a name, its policyRef names it.
pool() {
  local body
  body="$(jq -n --arg n "${1:-}" '{metadata: {name: "inference-pool", generation: 3},
    spec: ({destinations: [{kind: "InferenceWorkerSet", name: "copy-a"}, {kind: "InferenceWorkerSet", name: "copy-b"},
      {kind: "InferenceProvider", name: "provider-standin", namespace: "kpg-provider"},
      {kind: "InferenceWorkerSet", name: "alias-x"}, {kind: "InferenceWorkerSet", name: "alias-y"}]}
      + (if $n == "" then {} else {policyRef: {group: "kinference.buoyant.io", kind: "InferencePolicy", name: $n}} end)),
    status: {conditions: [{type: "ResolvedRefs", status: "True", observedGeneration: 3}]}}')"
  reply kubectl "get $POOL_RES inference-pool -n kpg -o json" "$body"
  reply kubectl "get $POOL_RES inference-pool -n kpg --ignore-not-found -o json" "$body"
}

# workerset <name> <upstream> <alias>...: the worker set, Ready at its
# generation, declaring <upstream> with these aliases; its status echoes them.
workerset() {
  local n="$1" up="$2"
  shift 2
  reply kubectl "get $IWS_RES $n -n kpg --ignore-not-found -o json" "$(jq -n --arg n "$n" --arg u "$up" \
    --args '{metadata: {name: $n, generation: 1}, spec: {models: [{name: $u, aliases: $ARGS.positional}]},
      status: {conditions: [{type: "Ready", status: "True", observedGeneration: 1}],
        models: [{upstreamName: $u, aliases: $ARGS.positional}]}}' "$@")"
}

# installed: the demo's additions are installed, recorded and tagged
# model-aliases (what additions_present reads).
installed() {
  local entries e owners=""
  # Both templates' dry-runs get every object's name: each entry is then
  # checked twice, which changes nothing.
  reply kubectl "apply --dry-run=client -f - -o name" "$(printf '%s\n' service/alias-x deployment.apps/alias-x \
    service/alias-y deployment.apps/alias-y \
    inferenceworkerset.kinference.buoyant.io/alias-x inferenceworkerset.kinference.buoyant.io/alias-y)"
  reply kubectl "get crd -o json" "$(jq -nc --arg n "$IWS_RES" '{items: [{metadata: {name: $n},
    spec: {group: "kinference.buoyant.io", scope: "Namespaced", names: {kind: "InferenceWorkerSet"}}}]}')"
  entries="$(printf '%s\n' namespace/kpg services/kpg/alias-x deployments.apps/kpg/alias-x services/kpg/alias-y \
    deployments.apps/kpg/alias-y "$IWS_RES/kpg/alias-x" "$IWS_RES/kpg/alias-y" \
    pool-destination/model-aliases/alias-x pool-destination/model-aliases/alias-y)"
  while read -r e; do
    [ "$e" = namespace/kpg ] || owners+="$e model-aliases"$'\n'
  done <<<"$entries"
  reply kubectl "get configmap kinference-playground-owned -n kpg --ignore-not-found -o json" "$(jq -n --arg e "$entries"$'\n' \
    --arg o "$owners" '{metadata: {name: "kinference-playground-owned",
      labels: {"app.kubernetes.io/managed-by": "kinference-playground"}}, data: {entries: $e, owners: $o}}')"
  for e in alias-x alias-y; do
    reply kubectl "get services $e -n kpg --ignore-not-found -o name" "service/$e"
    reply kubectl "get deployments.apps $e -n kpg --ignore-not-found -o name" "deployment.apps/$e"
    reply kubectl "get $IWS_RES $e -n kpg --ignore-not-found -o name" "inferenceworkerset.kinference.buoyant.io/$e"
  done
  workerset alias-x sim-alias-x chat chat-shared
  workerset alias-y sim-alias-y chat-shared
}

# sse <model>: a streamed chat completion whose chunks name <model>.
sse() {
  printf 'data: {"id":"c1","model":"%s","object":"chat.completion.chunk","choices":[{"index":0,"delta":{"role":"assistant"}}]}\n\n' "$1"
  printf 'data: {"id":"c1","model":"%s","object":"chat.completion.chunk","choices":[{"index":0,"delta":{"content":"x"}}]}\n\n' "$1"
  printf 'data: [DONE]\n\n'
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
  sse "$3" > "$(curl_key POST "$GW").$1"
}

# gw_503 <n> <body>: the n-th gateway request gets a 503 with exactly <body>.
gw_503() {
  gw_reply "$1" "HTTP/1.1 503 Service Unavailable" "content-length: ${#2}"
  printf '%s' "$2" > "$(curl_key POST "$GW").$1"
}

# idle_sims: both alias simulators and Kinference's view of them idle on
# every read.
idle_sims() {
  answer GET 127.0.0.1:49001/metrics "kinference_worker_queued_prompts_mean30s{model=\"sim-alias-x\",worker=\"$IP_X:8000\"} 0
kinference_worker_queued_prompts_mean30s{model=\"sim-alias-y\",worker=\"$IP_Y:8000\"} 0
kinference_worker_queued_prompts_mean30s{model=\"sim-model\",worker=\"$IP_A:8000\"} 0"
  answer GET 127.0.0.1:41004/metrics 'vllm:num_requests_waiting{model_name="sim-alias-x"} 0
vllm:num_requests_running{model_name="sim-alias-x"} 0'
  answer GET 127.0.0.1:41005/metrics 'vllm:num_requests_waiting{model_name="sim-alias-y"} 0
vllm:num_requests_running{model_name="sim-alias-y"} 0'
}

# aliases_cluster: everything above, as a recorded run on these pins showed.
aliases_cluster() {
  simulators alias-x alias-y copy-a copy-b
  copy_pod alias-x "$POD_X" "$IP_X"
  copy_pod alias-y "$POD_Y" "$IP_Y"
  pool
  installed
  idle_sims
  gw_served 1 "$POD_X" sim-alias-x
  gw_served 2 "$POD_X" sim-alias-x
  gw_served 3 "$POD_Y" sim-alias-y
  gw_503 4 "$NO_WORKERS"
}

# scenario: run model-aliases.sh against the stubs, every wait cut to one read.
scenario() {
  run env PATH="$REPO_ROOT/test/stubs/fixed:$REPO_ROOT/test/stubs/scenario:/usr/bin:/bin" INSTALL_DEMO_DIR="$DEMO" \
    SCN_IDLE_TIMEOUT=0 bash "$SCRIPT" ctx-a
}

# gw_data <n>: the request body the n-th gateway request sent (from the call log).
gw_data() {
  grep "^curl POST http://$GW rid=" "$STUB_CALL_LOG" | sed -n "${1}p" | sed 's/.* data=//'
}

# assert_all_dead: no port-forward outlived the scenario.
assert_all_dead() { all_dead "$STUB_PF_PIDS"; }

STEP1_CHECK="required check: model-aliases step 1: a request by the alias chat is served by alias-x, the worker set that declares it"
STEP2_CHECK="required check: model-aliases step 2: a request by the upstream name sim-alias-x is served by alias-x"
STEP3_CHECK="required check: model-aliases step 3: a request by the shared alias chat-shared is served by a worker set that declares it (alias-x or alias-y)"
STEP4_CHECK="required check: model-aliases step 4: a request for no-such-model, which no worker set serves, gets Kinference's 503"
