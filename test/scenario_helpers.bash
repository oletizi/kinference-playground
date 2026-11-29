# Shared setup for the scenario library tests: lib/scenario.sh runs against
# the curl and kubectl stubs in test/stubs/scenario (port-forwards that stay
# up until killed, held-open requests, HTTP answers from fixtures), with the
# library's waits shortened to zero.
load helpers

TRACES="$REPO_ROOT/test/fixtures/traces"
POD_A=copy-a-7459d55ddc-x9l7s
POD_B=copy-b-8467758b48-m8wbw
IP_A=10.244.0.13
IP_B=10.244.0.14

setup() {
  WORK="$(mktemp -d)"
  export STUB_CALL_LOG="$WORK/calls.log" STUB_FIXTURES="$WORK/fixtures"
  export STUB_PF_PIDS="$WORK/pf.pids" STUB_HOLD_PIDS="$WORK/hold.pids"
  : > "$STUB_CALL_LOG"; : > "$STUB_PF_PIDS"; : > "$STUB_HOLD_PIDS"
  mkdir -p "$STUB_FIXTURES/kubectl" "$STUB_FIXTURES/curl"
  export SCN_SETTLE_SECONDS=0 SCN_POLL_SECONDS=0 SCN_INDEX_REFRESH_SECONDS=0
  # The gateway's local port: free now, never a fixed one a running
  # scenario could hold. GW is the gateway's chat completions address.
  GW_PORT="$(free_port)" || return 1
  GW="127.0.0.1:$GW_PORT/v1/chat/completions"
  copy_pod copy-a "$POD_A" "$IP_A"
  copy_pod copy-b "$POD_B" "$IP_B"
  simulators copy-a copy-b
  printf 'a prompt\n' > "$WORK/prompt.txt"
}

# teardown: no stub process outlives a test, whatever the test did.
teardown() {
  local p
  for p in $(awk '{print $1}' "$STUB_PF_PIDS" "$STUB_HOLD_PIDS" 2>/dev/null); do kill "$p" 2>/dev/null || true; done
  if [ -n "${LISTENER_PID:-}" ]; then kill "$LISTENER_PID" 2>/dev/null || true; fi
  rm -rf "$WORK"
}

# scn <shell>: run in a fresh bash with the scenario stubs first on PATH and
# lib/scenario.sh and lib/findings.sh loaded. The runner's trap calls
# scn_cleanup, as a scenario's must.
scn() {
  run env PATH="$REPO_ROOT/test/stubs/scenario:$REPO_ROOT/test/stubs:/usr/bin:/bin" bash -c \
    "source '$REPO_ROOT/lib/common.sh'; source '$REPO_ROOT/lib/scenario.sh'; source '$REPO_ROOT/lib/findings.sh'; NAMESPACE=kpg; GATEWAY_LOCAL_PORT=$GW_PORT; MODEL_NAME=sim-model; $1"
}

# copy_pod <copy> <pod> <ip>: the copy's Deployment has one pod.
copy_pod() {
  reply kubectl "get pods -n kpg -l app.kubernetes.io/name=$1 -o json" \
    "$(jq -n --arg n "$2" --arg ip "$3" '{items: [{metadata: {name: $n, uid: ("uid-" + $n)},
      status: {podIP: $ip, containerStatuses: [{restartCount: 0}]}}]}')"
}

# simulators <name>...: the playground simulators (Deployments labelled
# app.kubernetes.io/component=model-server-copy) in namespace kpg.
simulators() {
  reply kubectl "get deployments -n kpg -l app.kubernetes.io/component=model-server-copy -o json" \
    "$(printf '%s\n' "$@" | jq -R '{metadata: {name: .}}' | jq -sc '{items: .}')"
}

# curl_key <METHOD> <url-without-scheme>: the fixture path for that call.
curl_key() { local k="$1 $2"; printf '%s/curl/%s' "$STUB_FIXTURES" "${k//\//%}"; }

# answer <METHOD> <url> <body> [n]: the (n-th) call gets <body>.
answer() {
  local f
  f="$(curl_key "$1" "$2")"
  printf '%s\n' "$3" > "$f${4:+.$4}"
}

# answer_file <METHOD> <url> <body-file> [headers-file]: answer from files.
answer_file() {
  local f
  f="$(curl_key "$1" "$2")"
  cp "$3" "$f"
  if [ -n "${4:-}" ]; then cp "$4" "$f.headers"; fi
}

# answer_headers <METHOD> <url> <status-line> [header-line]...: headers only.
answer_headers() {
  local f
  f="$(curl_key "$1" "$2")"
  shift 2
  printf '%s\r\n' "$@" > "$f.headers"
  printf '\r\n' >> "$f.headers"
}

# kmetrics <n> <a-mean> <b-mean> [blocks] [workers]: the n-th read of
# Kinference's admin /metrics.
kmetrics() {
  answer GET 127.0.0.1:49001/metrics "kinference_index_blocks ${4:-0}
kinference_index_workers ${5:-0}
kinference_worker_queued_prompts_mean30s{model=\"sim-model\",worker=\"$IP_A:8000\"} $2
kinference_worker_queued_prompts_mean30s{model=\"sim-model\",worker=\"$IP_B:8000\"} $3" "$1"
}

# smetrics <port> <n> [queries]: the n-th read of a copy's /metrics (idle:
# nothing waiting or running); with no queries, the counter has no sample
# yet (a copy that served nothing).
smetrics() {
  local body='vllm:num_requests_waiting{model_name="sim-model"} 0
vllm:num_requests_running{model_name="sim-model"} 0'
  if [ -n "${3:-}" ]; then body="$body
vllm:prefix_cache_queries_total{model_name=\"sim-model\"} $3"; fi
  answer GET "127.0.0.1:$1/metrics" "$body" "$2"
}

# all_dead <pid-file>: fail unless every pid (first word of each line) in
# the file has exited.
all_dead() {
  local p
  [ -s "$1" ] || { echo "no pids recorded in $1" >&2; return 1; }
  for p in $(awk '{print $1}' "$1"); do
    if kill -0 "$p" 2>/dev/null; then echo "pid $p from $1 is still running" >&2; return 1; fi
  done
}
