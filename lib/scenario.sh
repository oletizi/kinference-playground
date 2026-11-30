#!/usr/bin/env bash
# The scenario library: requests through the gateway, attribution, held-open
# load, the queue signal, cache warm and reset, and report lines. Source this
# (after lib/common.sh and lib/config.sh, with config_load done and the demo's
# pins.env sourced for MODEL_NAME); do not execute. Check results and the
# cache finding are in lib/findings.sh; busy, queue, warm and reset are in
# lib/scenario_measure.sh, and the idle wait and the provider stand-in's log
# check in lib/scenario_checks.sh, both sourced from here.
#
#   gw_open <ctx>      port-forwards, from 127.0.0.1: the gateway on
#                      GATEWAY_LOCAL_PORT, and each playground simulator's
#                      Service (SCN_SIMULATORS), the provider stand-in's
#                      Service and Kinference's admin port on ports kubectl
#                      picks. Dies naming GATEWAY_LOCAL_PORT and the port if
#                      it is taken.
#   gw_close           stop every forward and held request (scn_cleanup)
#   send <id> <tenant> <prompt-file> [model]
#                      one request through the gateway, for <model> (default
#                      MODEL_NAME); a <prompt-file> named *.messages.json
#                      is a JSON array of {role, content} turns, sent as
#                      the request's messages. Prints one JSON line {id, request_id,
#                      status, destination, rule, pod, model, models, text}:
#                      model is the one asked for, models the distinct model
#                      fields of the response's chunks (a 200's; [] if none),
#                      text Kinference's no-workers 503 body (else "").
#                      With SCN_EVIDENCE_DIR set, each response's headers and
#                      body are kept there as <request-id>.headers and .body.
#   report_line <step> <expect> <actual-json> <explanation> <source>
#                      one report line. <source> policy-reading prints the
#                      explanation after "per the policy:". <source>
#                      kinference is accepted only for a 403 whose body named
#                      a rule, or a 503 whose body is Kinference's no-workers
#                      text: the library writes "Kinference reported: ..."
#                      from that rule or text itself, and any explanation
#                      follows as "(per the policy: ...)". Kinference gives
#                      no reason on a 200, so nothing else may be labelled as
#                      its report.
#   scn_cleanup        stop everything this library started; never fails
#
# Processes and traps: the scenario runner owns the traps. gw_open and
# hold_busy start processes that must stop when the scenario stops, so they
# refuse to run unless the runner's EXIT trap calls scn_cleanup, e.g.
#     trap scn_cleanup EXIT; trap 'exit 130' INT; trap 'exit 143' TERM
# and unless they run in the runner's own shell (not in $(...) or another
# subshell, where what they start would be tracked by a copy of the shell
# that is gone). The library never sets, replaces or clears a trap, so a
# caller's trap stays as the caller wrote it. Every other function only reads
# the ports gw_open opened and can run inside $(...).
#
# Attribution: which destination served a
# request comes only from that request's response. A 200 names its pod in
# x-inference-pod (the simulator sets it from POD_NAME; the gateway passes it
# through), mapped by pod name prefix and, when the response names it,
# namespace: copy-a-* and copy-b-* in NAMESPACE, provider-standin-* in the
# provider stand-in's namespace, and <simulator>-<hash>-<hash> in NAMESPACE
# for any other simulator gw_open forwarded (a demo's additions). A 403 whose
# body names a rule is a refusal, and a 503 naming no pod whose whole body is
# "no workers serve model `<model>`" is Kinference finding no worker set for
# the model: either way Kinference picked no destination (destination
# "none"). Anything else is "unknown": a destination is never guessed or
# inferred from counters.

_SCN_LIB="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/ownership.sh
source "$_SCN_LIB/ownership.sh"

# ---- Numbers, in one place: values measured while building the playground,
# against the pinned simulator and Kinference. Tests shorten the
# waits through the environment; scenarios use these as they are.
# The example policy's avoid-busy-replicas drops a copy with more than this many
# queued prompts. It matches the shipped example policy only; the scenarios refuse
# any other policy (SCN_EXAMPLE_SPEC_SHA256 in lib/scenario_run.sh).
: "${SCN_QUEUE_THRESHOLD:=2}"
# The queue signal is settled when two reads this many seconds apart are on
# the same side of the threshold.
: "${SCN_SETTLE_SECONDS:=4}"
# Pause between read pairs while waiting.
: "${SCN_POLL_SECONDS:=2}"
# Making a copy busy: held-open requests per copy, each a prompt of this many words
# answered with this many tokens (about 30 s of simulated decoding each).
: "${SCN_BUSY_REQUESTS:=6}"
: "${SCN_BUSY_PROMPT_WORDS:=300}"
: "${SCN_BUSY_MAX_TOKENS:=300}"
# Keeping a copy busy for a while (hold_busy ... replenish): client loops per
# copy, each re-sending a request of this many words, with this max_tokens,
# as soon as the last completes.
: "${SCN_HOLD_LOOPS:=6}"
: "${SCN_HOLD_WORDS:=30}"
: "${SCN_HOLD_MAX_TOKENS:=30}"
# A held request gives up after this long if nothing stops it.
: "${SCN_BUSY_REQUEST_MAX_SECONDS:=900}"
# Waits for the queue signal (wait_queue_settled): to settle above the
# threshold, to settle at or below it, and to drain below it after the load
# stops (stopping clients does not cancel queued work; draining took about
# 105 s when measured while building the playground).
: "${SCN_BUSY_SETTLE_TIMEOUT:=180}"
: "${SCN_BELOW_SETTLE_TIMEOUT:=180}"
: "${SCN_DRAIN_TIMEOUT:=600}"
# wait_idle: the wait for a copy to be truly idle (nothing waiting or running
# on the copy, Kinference's mean 0); as long as a drain may take.
: "${SCN_IDLE_TIMEOUT:=600}"
# provider_saw: the pause after the marker request before reading the
# provider stand-in's log.
: "${SCN_PROVIDER_LOG_SECONDS:=2}"
# Warming a copy and resetting its cache: the simulators' KV block size, the
# warm request's max_tokens, and the wait for Kinference's index gauges
# (refreshed at most every 10 s).
: "${SCN_BLOCK_SIZE:=16}"
: "${SCN_WARM_MAX_TOKENS:=1}"
: "${SCN_INDEX_REFRESH_SECONDS:=11}"
# A scenario request's max_tokens, and time limits for a request, a metrics
# read and a port-forward to come up.
: "${SCN_SEND_MAX_TOKENS:=3}"
: "${SCN_REQUEST_MAX_SECONDS:=120}"
: "${SCN_HTTP_MAX_SECONDS:=10}"
: "${SCN_FORWARD_READY_SECONDS:=15}"

# Names and ports from base/manifests and base/values.
SCN_GATEWAY_SERVICE=kinference-gw-gatewayd
SCN_GATEWAY_PORT=8080
# routing-policy's two copies (the base install's simulators).
# shellcheck disable=SC2034 # used by the scenario scripts and tests
SCN_COPIES=(copy-a copy-b)
# Every playground simulator, the base's and every demo's additions', is a
# Deployment in NAMESPACE with this label (base/manifests/copy.yaml.tmpl).
SCN_SIM_SELECTOR=app.kubernetes.io/component=model-server-copy
SCN_COPY_PORT=8000
SCN_ADMIN_SERVICE=kinference
SCN_ADMIN_PORT=9001
SCN_TENANT_HEADER="x-tenant"
SCN_PROVIDER_SERVICE=provider-standin
SCN_PROVIDER_POD_PREFIX=provider-standin-

# ---- State (this shell only).
_SCN_CTX=""
_SCN_TMP=""
_SCN_FWD_KEYS=()
_SCN_FWD_PIDS=()
_SCN_FWD_PORTS=()
_SCN_LOAD_COPIES=()
_SCN_LOAD_PIDS=()
_SCN_FWD_ERR=""
# SCN_SIMULATORS: the simulator Deployments in NAMESPACE, read live by gw_open.
SCN_SIMULATORS=()

# _scn_require_owner <what>: die unless this is the runner's shell and its
# EXIT trap calls scn_cleanup.
_scn_require_owner() {
  local t
  [ "${BASH_SUBSHELL:-0}" = 0 ] ||
    die "$1 must run in the scenario's own shell, not in a subshell or \$(...): what it starts would outlive it untracked"
  t="$(trap -p EXIT)"
  case "$t" in
    *scn_cleanup*) ;;
    *) die "$1: the scenario's EXIT trap must call scn_cleanup first (trap scn_cleanup EXIT), so forwards and held requests stop when the scenario stops" ;;
  esac
}

scn_cleanup() {
  local p
  for p in ${_SCN_LOAD_PIDS[@]+"${_SCN_LOAD_PIDS[@]}"} ${_SCN_FWD_PIDS[@]+"${_SCN_FWD_PIDS[@]}"}; do
    kill "$p" 2>/dev/null || true
  done
  for p in ${_SCN_LOAD_PIDS[@]+"${_SCN_LOAD_PIDS[@]}"} ${_SCN_FWD_PIDS[@]+"${_SCN_FWD_PIDS[@]}"}; do
    wait "$p" 2>/dev/null || true
  done
  _SCN_LOAD_COPIES=(); _SCN_LOAD_PIDS=()
  _SCN_FWD_KEYS=(); _SCN_FWD_PIDS=(); _SCN_FWD_PORTS=()
  SCN_SIMULATORS=()
  if [ -n "$_SCN_TMP" ]; then rm -rf "$_SCN_TMP"; fi
  _SCN_TMP=""
  _SCN_CTX=""
}

gw_close() { scn_cleanup; }

# _scn_simulators: the names of every playground simulator in NAMESPACE (the
# Deployments labelled SCN_SIM_SELECTOR), read live, one per line, sorted.
# Dies if there are none.
_scn_simulators() {
  local json names
  json="$(kubectl --context "$_SCN_CTX" get deployments -n "$NAMESPACE" -l "$SCN_SIM_SELECTOR" -o json)" ||
    die "cannot list the playground simulators (deployments -l $SCN_SIM_SELECTOR) in namespace $NAMESPACE (context $_SCN_CTX)"
  names="$(jq -r '.items[]?.metadata.name' <<<"$json" | sort)" ||
    die "cannot read the playground simulators in namespace $NAMESPACE"
  [ -n "$names" ] || die "no playground simulators (deployments -l $SCN_SIM_SELECTOR) in namespace $NAMESPACE (context $_SCN_CTX); run: just demo routing-policy install"
  printf '%s\n' "$names"
}

# _scn_forward <key> <namespace> <service> <remote-port> [local-port]: start a
# port-forward from 127.0.0.1 and record it under <key>; no local port means
# kubectl picks one. Returns 1 with kubectl's output in _SCN_FWD_ERR if the
# forward does not come up within SCN_FORWARD_READY_SECONDS.
_scn_forward() {
  local key="$1" ns="$2" svc="$3" remote="$4" lport="${5:-}" logf pid port="" tries
  logf="$_SCN_TMP/forward-$key.log"
  kubectl --context "$_SCN_CTX" -n "$ns" port-forward --address 127.0.0.1 "svc/$svc" "$lport:$remote" > "$logf" 2>&1 &
  pid=$!
  # Recorded before the wait, so scn_cleanup stops it whatever happens next.
  _SCN_FWD_KEYS+=("$key"); _SCN_FWD_PIDS+=("$pid"); _SCN_FWD_PORTS+=("")
  tries=$(( SCN_FORWARD_READY_SECONDS * 5 ))
  while [ "$tries" -gt 0 ]; do
    port="$(sed -n 's/^Forwarding from 127\.0\.0\.1:\([0-9][0-9]*\) .*/\1/p' "$logf" | head -n 1)"
    if [ -n "$port" ]; then
      _SCN_FWD_PORTS[${#_SCN_FWD_PORTS[@]}-1]="$port"
      return 0
    fi
    if ! kill -0 "$pid" 2>/dev/null; then break; fi
    sleep 0.2
    tries=$(( tries - 1 ))
  done
  _SCN_FWD_ERR="$(tr '\n' ' ' < "$logf")"
  [ -n "$_SCN_FWD_ERR" ] || _SCN_FWD_ERR="no output from kubectl port-forward within ${SCN_FORWARD_READY_SECONDS}s"
  return 1
}

# _scn_port <key>: the local port of forward <key> (gateway, copy-a, copy-b, admin).
_scn_port() {
  local i
  for i in ${_SCN_FWD_KEYS[@]+"${!_SCN_FWD_KEYS[@]}"}; do
    if [ "${_SCN_FWD_KEYS[$i]}" = "$1" ] && [ -n "${_SCN_FWD_PORTS[$i]}" ]; then
      printf '%s\n' "${_SCN_FWD_PORTS[$i]}"
      return 0
    fi
  done
  die "no port-forward for $1: call gw_open <kube-context> first"
}

gw_open() {
  local ctx="${1:-}" p c sims
  [ -n "$ctx" ] || die "usage: gw_open <kube-context>"
  [ -n "${NAMESPACE:-}" ] || die "gw_open: NAMESPACE is not set; call config_load first"
  [ -n "${GATEWAY_LOCAL_PORT:-}" ] || die "gw_open: GATEWAY_LOCAL_PORT is not set; call config_load first"
  _scn_require_owner gw_open
  [ -z "$_SCN_CTX" ] || die "gw_open: forwards are already open (context $_SCN_CTX); call gw_close first"
  need kubectl curl jq
  p="$GATEWAY_LOCAL_PORT"
  if (: <>"/dev/tcp/127.0.0.1/$p") 2>/dev/null; then
    die "GATEWAY_LOCAL_PORT=$p: port $p on 127.0.0.1 is already in use; stop what is listening on it or set GATEWAY_LOCAL_PORT in config.local.env to a free port"
  fi
  _SCN_TMP="$(mktemp -d)" || die "gw_open: cannot create a temporary directory"
  _SCN_CTX="$ctx"
  _scn_forward gateway "$NAMESPACE" "$SCN_GATEWAY_SERVICE" "$SCN_GATEWAY_PORT" "$p" ||
    die "GATEWAY_LOCAL_PORT=$p: kubectl could not forward port $p to svc/$SCN_GATEWAY_SERVICE in namespace $NAMESPACE (context $ctx): $_SCN_FWD_ERR; if port $p is in use, set GATEWAY_LOCAL_PORT in config.local.env to a free port"
  sims="$(_scn_simulators)" || exit 1
  while read -r c; do SCN_SIMULATORS+=("$c"); done <<<"$sims"
  for c in "${SCN_SIMULATORS[@]}"; do
    _scn_forward "$c" "$NAMESPACE" "$c" "$SCN_COPY_PORT" ||
      die "gw_open: kubectl could not forward to svc/$c in namespace $NAMESPACE (context $ctx): $_SCN_FWD_ERR"
  done
  _scn_forward provider "$NAMESPACE$OWN_PROVIDER_NS_SUFFIX" "$SCN_PROVIDER_SERVICE" "$SCN_COPY_PORT" ||
    die "gw_open: kubectl could not forward to svc/$SCN_PROVIDER_SERVICE in namespace $NAMESPACE$OWN_PROVIDER_NS_SUFFIX (context $ctx): $_SCN_FWD_ERR"
  _scn_forward admin "$NAMESPACE" "$SCN_ADMIN_SERVICE" "$SCN_ADMIN_PORT" ||
    die "gw_open: kubectl could not forward to Kinference's admin port (svc/$SCN_ADMIN_SERVICE:$SCN_ADMIN_PORT in namespace $NAMESPACE, context $ctx): $_SCN_FWD_ERR"
  log "gateway on 127.0.0.1:$p (GATEWAY_LOCAL_PORT); simulators ${SCN_SIMULATORS[*]}, the provider stand-in and Kinference's admin port forwarded (context $ctx)"
}

# _scn_model: MODEL_NAME, or die.
_scn_model() {
  [ -n "${MODEL_NAME:-}" ] || die "MODEL_NAME is not set; source the demo's pins.env first"
  printf '%s\n' "$MODEL_NAME"
}

# _scn_prompt <file>: the prompt text; die if the file is missing or empty.
_scn_prompt() {
  [ -s "$1" ] || die "prompt file $1 is missing or empty"
  cat "$1"
}

# _scn_chat_json <content> <max_tokens> <stream:true|false> [model]: a chat
# request body, for <model> (default MODEL_NAME).
_scn_chat_json() {
  local model="${4:-}"
  if [ -z "$model" ]; then model="$(_scn_model)" || exit 1; fi
  jq -nc --arg m "$model" --arg c "$1" --argjson t "$2" --argjson s "$3" \
    '{model: $m, messages: [{role: "user", content: $c}], max_tokens: $t, stream: $s}' ||
    die "cannot build a request body"
}

# _scn_chat_turns_json <messages-file> <max_tokens> <stream> <model>: a chat
# request body whose messages are the file's turns, a JSON array of
# {role, content}.
_scn_chat_turns_json() {
  jq -e 'type == "array" and length > 0 and all(.[]; (.role | type) == "string" and (.content | type) == "string")' \
    "$1" > /dev/null 2>&1 || die "prompt file $1 is not a JSON array of {role, content} turns"
  jq -c --arg m "$4" --argjson t "$2" --argjson s "$3" \
    '{model: $m, messages: [.[] | {role, content}], max_tokens: $t, stream: $s}' "$1" ||
    die "cannot build a request body from $1"
}

# _scn_request_id <label>: a fresh x-request-id ending in <label>.
_scn_request_id() {
  local r now
  r="$(od -An -N4 -tx4 /dev/urandom | tr -d ' \n')" || die "cannot read /dev/urandom for a request id"
  now="$(date +%s)" || die "cannot read the time for a request id"
  printf 'kpg-%s-%s-%s\n' "$now" "$r" "$1"
}

# _scn_header <headers-file> <name>: the first value of header <name>, or nothing.
_scn_header() {
  awk -v n="$2:" 'tolower($1) == n { v = $2; sub(/\r$/, "", v); print v; exit }' "$1"
}

# _scn_demo_sim <pod>: the simulator gw_open forwarded (other than
# routing-policy's copies) whose Deployment made <pod>: the pod is named
# <simulator>-<replicaset hash>-<pod hash>. Nothing if none matches.
_scn_demo_sim() {
  local s rest
  for s in ${SCN_SIMULATORS[@]+"${SCN_SIMULATORS[@]}"}; do
    case "$s" in copy-a|copy-b) continue ;; esac
    rest="${1#"$s"-}"
    if [ "$rest" != "$1" ] && [[ "$rest" =~ ^[a-z0-9]+-[a-z0-9]+$ ]]; then printf '%s\n' "$s"; return 0; fi
  done
}

# _scn_destination <pod> <namespace-header>: copy-a, copy-b, provider, a
# demo simulator's name, or unknown.
_scn_destination() {
  local d want
  case "$1" in
    copy-a-?*) d="copy-a"; want="$NAMESPACE" ;;
    copy-b-?*) d="copy-b"; want="$NAMESPACE" ;;
    "$SCN_PROVIDER_POD_PREFIX"?*) d=provider; want="$NAMESPACE$OWN_PROVIDER_NS_SUFFIX" ;;
    *)
      d="$(_scn_demo_sim "$1")"; want="$NAMESPACE"
      if [ -z "$d" ]; then echo unknown; return 0; fi ;;
  esac
  if [ -n "$2" ] && [ "$2" != "$want" ]; then echo unknown; else echo "$d"; fi
}

# _scn_response_models <body-file>: the distinct model fields of the
# response's JSON lines and server-sent-event chunks, as a JSON array.
_scn_response_models() {
  sed 's/^data: //' "$1" | jq -cR -s '[split("\n")[] | fromjson? | objects | .model | strings] | unique' ||
    die "send: cannot read the model fields of the response in $1"
}

send() {
  local id="${1:-}" tenant="${2:-}" file="${3:-}" model="${4:-}" port prompt body rid out code pod ns dest=unknown rule=""
  local text="" got re models="[]"
  [ "$#" -eq 3 ] || [ "$#" -eq 4 ] || die "usage: send <id> <tenant> <prompt-file> [model]"
  [[ "$id" =~ ^[A-Za-z0-9._-]+$ ]] || die "send: id '$id' must be letters, digits, '.', '_' or '-'"
  [ -n "$tenant" ] || die "send: tenant is empty"
  if [ -z "$model" ]; then model="$(_scn_model)" || exit 1; fi
  port="$(_scn_port gateway)" || exit 1
  prompt="$(_scn_prompt "$file")" || exit 1
  if [[ "$file" == *.messages.json ]]; then
    body="$(_scn_chat_turns_json "$file" "$SCN_SEND_MAX_TOKENS" true "$model")" || exit 1
  else
    body="$(_scn_chat_json "$prompt" "$SCN_SEND_MAX_TOKENS" true "$model")" || exit 1
  fi
  rid="$(_scn_request_id "$id")" || exit 1
  out="$_SCN_TMP/send-$rid"
  code="$(curl -sS -o "$out.body" -D "$out.headers" -w '%{http_code}' --max-time "$SCN_REQUEST_MAX_SECONDS" \
    -H 'content-type: application/json' -H "$SCN_TENANT_HEADER: $tenant" -H "x-request-id: $rid" \
    "http://127.0.0.1:$port/v1/chat/completions" -d "$body")" ||
    die "send: request $rid through the gateway on 127.0.0.1:$port did not complete"
  pod="$(_scn_header "$out.headers" x-inference-pod)" || die "send: cannot read the headers of $rid"
  ns="$(_scn_header "$out.headers" x-inference-namespace)" || die "send: cannot read the headers of $rid"
  case "$code" in
    200) dest="$(_scn_destination "$pod" "$ns")" || exit 1 ;;
    403)
      # Kinference's refusal names the rule: "every candidate was excluded
      # by rule `<rule>` (onEmpty: Reject)". It covers every destination.
      # shellcheck disable=SC2016 # the backticks are literal
      rule="$(sed -n 's/.*excluded by rule `\([^`]*\)`.*/\1/p' "$out.body" | head -n 1)"
      if [ -n "$rule" ]; then
        dest=none
      else
        log "send $id: the 403 body for $rid does not match Kinference's recorded refusal shape; body: $(head -c 300 "$out.body" | tr '\n' ' ')"
      fi ;;
    503)
      # Kinference's answer when no worker set serves the model, as recorded
      # on the pinned stack: plain text, no x-inference-pod.
      got="$(head -c 300 "$out.body")"
      # shellcheck disable=SC2016 # the backticks are literal
      re='^no workers serve model `[^`]+`$'
      if [ -z "$pod" ] && [[ "$got" =~ $re ]]; then
        dest=none; text="$got"
      else
        log "send $id: the 503 body for $rid does not match Kinference's recorded no-workers shape; body: $(tr '\n' ' ' <<<"$got")"
      fi ;;
  esac
  if [ "$code" = 200 ]; then models="$(_scn_response_models "$out.body")" || exit 1; fi
  if [ -n "${SCN_EVIDENCE_DIR:-}" ]; then
    if ! { mkdir -p "$SCN_EVIDENCE_DIR" && cp "$out.headers" "$SCN_EVIDENCE_DIR/$rid.headers" &&
      cp "$out.body" "$SCN_EVIDENCE_DIR/$rid.body"; }; then
      die "send: cannot keep the evidence for $rid in SCN_EVIDENCE_DIR=$SCN_EVIDENCE_DIR"
    fi
  fi
  log "send $id: request $rid, HTTP $code, x-inference-pod '${pod}', destination $dest${rule:+, rule $rule}"
  jq -nc --arg id "$id" --arg rid "$rid" --argjson s "$code" --arg d "$dest" --arg r "$rule" --arg p "$pod" \
    --arg m "$model" --argjson ms "$models" --arg t "$text" \
    '{id: $id, request_id: $rid, status: $s, destination: $d, rule: $r, pod: $p, model: $m, models: $ms, text: $t}' ||
    die "send: cannot print the result of $rid"
}

report_line() {
  local why dest status rule got text
  [ "$#" -eq 5 ] || die "usage: report_line <step> <expect> <actual-json> <explanation> <source>"
  case "$5" in kinference|policy-reading) ;; *) die "report_line: source must be kinference or policy-reading, not '$5'" ;; esac
  dest="$(jq -er '.destination' <<<"$3" 2>/dev/null)" || die "report_line: '$3' is not a send result"
  status="$(jq -er '.status' <<<"$3")" || die "report_line: '$3' has no status"
  rule="$(jq -r '.rule // ""' <<<"$3")" || die "report_line: cannot read the rule of '$3'"
  text="$(jq -r '.text // ""' <<<"$3")" || die "report_line: cannot read the text of '$3'"
  got="$dest (HTTP $status${rule:+, rule $rule})"
  if [ "$5" = kinference ] && [ "$status" = 503 ] && [ -n "$text" ]; then
    # Kinference's no-workers body, verbatim (send keeps it only in that shape).
    why="Kinference reported: $text${4:+ (per the policy: $4)}"
  elif [ "$5" = kinference ]; then
    # Only a refusal naming a rule carries Kinference's own reason.
    [ "$status" = 403 ] && [ -n "$rule" ] ||
      die "report_line step $1: source kinference needs a 403 whose body named a rule or a 503 with Kinference's no-workers text; this result is HTTP $status with rule '$rule', so Kinference reported no reason"
    why="Kinference reported: every candidate was excluded by rule \`$rule\`${4:+ (per the policy: $4)}"
  else
    why="per the policy: $4"
  fi
  printf 'step %s: expected %s; got %s; %s\n' "$1" "$2" "$got" "$why"
}

# shellcheck source=lib/scenario_measure.sh
source "$_SCN_LIB/scenario_measure.sh"
# shellcheck source=lib/scenario_checks.sh
source "$_SCN_LIB/scenario_checks.sh"
