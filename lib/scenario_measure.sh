#!/usr/bin/env bash
# Held-open load, the queue signal, cache warm and reset, and pool
# membership. Sourced by lib/scenario.sh (its constants, forwards and request
# helpers); do not source or execute it on its own.
#
#   hold_busy <copy> <n> [replenish]
#                             n held-open requests straight to the copy's
#                             Service (runner's shell only; see scenario.sh).
#                             With replenish: n client loops instead, each
#                             re-sending a SCN_HOLD_WORDS-word request
#                             (max_tokens SCN_HOLD_MAX_TOKENS) as soon as
#                             the last completes, until released. A one-off
#                             batch drains; the loops keep the queue full
#                             for as long as the hold runs, while a request
#                             queued behind them still completes.
#   hold_busy <simulator> <n> replenish <model>
#                             the same hold on any simulator gw_open
#                             forwarded (a demo's), its requests for <model>
#   release_busy <simulator>  stop that simulator's held requests. It still
#                             works through what it already queued: wait for
#                             the queue signal to drain (SCN_DRAIN_TIMEOUT).
#   wait_queue_settled <copy> <above|below> <threshold> <timeout-seconds> [model]
#                             settled | changed | timeout. With <model>, any
#                             forwarded simulator, in Kinference's series for
#                             that model (as wait_idle)
#   queue_still <copy> <above|below> <threshold> [model]
#                             settled | changed: one more read pair, right
#                             after a probe
#   warm <simulator> <prompt-file>
#                             verified | unverified
#   reset_caches              verified | unverified; dies, changing nothing,
#                             while any simulator has requests
#   copies_membership         one JSON line: each copy's pods (name, uid,
#                             restarts, ip), to compare before and after
#   sims_membership <sim>...  the same for any simulators (pods labelled
#                             app.kubernetes.io/name=<sim>), sorted by name
#
# Busy: the copies run --max-num-seqs=1, so with n
# held-open, non-streamed requests of SCN_BUSY_PROMPT_WORDS words and
# max_tokens SCN_BUSY_MAX_TOKENS, one runs and the rest wait. They go to the
# copy's Service, not through the gateway, so Kinference does not route them.
#
# Queue signal: Kinference's
# kinference_worker_queued_prompts_mean30s{model="<MODEL_NAME>",worker="<pod-ip>:8000"}
# on its admin port's /metrics. "above" means greater than the threshold
# (the example policy drops a copy with more than 2), "below" at or below it. Busy
# means observed busy: a state counts once two reads SCN_SETTLE_SECONDS apart
# are on the same side. wait_queue_settled reads pairs until one settles on
# the wanted side (settled); when the time is up it reports changed if some
# read reached that side but did not stay, else timeout. Around a probe:
# wait_queue_settled before it, queue_still after it; anything but settled
# for both makes the step inconclusive (check_result in lib/findings.sh).
#
# Warm: one direct, non-streamed request with the prompt to the
# simulator's Service (any of SCN_SIMULATORS), max_tokens SCN_WARM_MAX_TOKENS.
# Verified when, after the index refresh, Kinference's kinference_index_blocks
# is at least floor(prompt_tokens / SCN_BLOCK_SIZE), kinference_index_workers
# is the number of simulators warmed since the last reset_caches (this one
# included; since gw_open if no reset ran), and the simulator's
# vllm:prefix_cache_queries_total rose by prompt_tokens. Run reset_caches
# first: the check expects only the simulators warmed since in the index.
#
# Reset: every playground simulator in NAMESPACE (SCN_SIMULATORS, checked
# live against the Deployments), not only routing-policy's copies, since a
# demo's simulator left warm would hold blocks in Kinference's one index. It
# is global, so first it reads each simulator's vllm:num_requests_waiting
# and vllm:num_requests_running, and if any is above 0 it dies naming the
# busy simulators: it never resets, or stops, another scenario's load. Then
# POST /sleep and POST /wake_up on each (no restart, so pool membership is
# unchanged). Verified when each simulator's GET /is_sleeping reads
# {"is_sleeping":false} and, after the index refresh, kinference_index_blocks
# is 0.

# _scn_copy <copy>: die unless <copy> is one of routing-policy's copies (SCN_COPIES).
_scn_copy() {
  case "$1" in copy-a|copy-b) ;; *) die "'$1' is not a simulator copy; use ${SCN_COPIES[*]}" ;; esac
}

# _scn_sim <name>: die unless <name> is one of the simulators gw_open forwarded.
_scn_sim() {
  local s
  [ "${#SCN_SIMULATORS[@]}" -gt 0 ] || die "no simulators are forwarded: call gw_open <kube-context> first"
  for s in "${SCN_SIMULATORS[@]}"; do [ "$s" = "$1" ] && return 0; done
  die "'$1' is not a playground simulator in namespace $NAMESPACE; they are: ${SCN_SIMULATORS[*]}"
}

# _scn_warmed_file: the file listing the simulators warmed since the last
# reset (in gw_open's directory, so warm and reset_caches can run in $(...)).
_scn_warmed_file() {
  [ -n "$_SCN_TMP" ] || die "call gw_open <kube-context> first"
  printf '%s/warmed\n' "$_SCN_TMP"
}

# _scn_hold_loop <port> <copy> <loop> <body>: run in the background; sends
# one held request after another (ids busy-<copy>-<loop>-<k>) until stopped.
# TERM stops the request in flight too, so nothing outlives the loop. A
# request that fails is logged and re-sent after SCN_POLL_SECONDS; a hold
# that never fills the queue shows up as the settle's timeout.
_scn_hold_loop() {
  local port="$1" copy="$2" loop="$3" body="$4" k=0 rid c=""
  trap 'if [ -n "$c" ]; then kill "$c" 2>/dev/null; wait "$c" 2>/dev/null; fi; exit 0' TERM
  while :; do
    k=$(( k + 1 ))
    rid="$(_scn_request_id "busy-$copy-$loop-$k")" || exit 1
    curl -s -o /dev/null --max-time "$SCN_BUSY_REQUEST_MAX_SECONDS" -H 'content-type: application/json' \
      -H "x-request-id: $rid" "http://127.0.0.1:$port/v1/chat/completions" -d "$body" > /dev/null 2>&1 &
    c=$!
    if ! wait "$c"; then
      log "hold on $copy: request $rid did not complete; sending the next in ${SCN_POLL_SECONDS}s"
      sleep "$SCN_POLL_SECONDS"
    fi
    c=""
  done
}

hold_busy() {
  local copy="${1:-}" n="${2:-}" mode="${3:-}" model="${4:-}" port body words="" i rid
  local nw="$SCN_BUSY_PROMPT_WORDS" nt="$SCN_BUSY_MAX_TOKENS"
  [ "$#" -eq 2 ] || { [ "$#" -eq 3 ] && [ "$mode" = replenish ]; } || { [ "$#" -eq 4 ] && [ "$mode" = replenish ] && [ -n "$model" ]; } ||
    die "usage: hold_busy <copy> <n> [replenish]; or: hold_busy <simulator> <n> replenish <model>"
  _scn_require_owner hold_busy
  _scn_idle_target "$copy" "$model"
  [[ "$n" =~ ^[1-9][0-9]*$ ]] || die "hold_busy: n='$n' must be a positive integer"
  port="$(_scn_port "$copy")" || exit 1
  if [ -n "$mode" ]; then nw="$SCN_HOLD_WORDS"; nt="$SCN_HOLD_MAX_TOKENS"; fi
  for (( i = 1; i <= nw; i++ )); do words+=" busy$i"; done
  body="$(_scn_chat_json "${words# }" "$nt" false "$model")" || exit 1
  for (( i = 1; i <= n; i++ )); do
    if [ -n "$mode" ]; then
      _scn_hold_loop "$port" "$copy" "$i" "$body" &
    else
      rid="$(_scn_request_id "busy-$copy-$i")" || exit 1
      curl -s -o /dev/null --max-time "$SCN_BUSY_REQUEST_MAX_SECONDS" -H 'content-type: application/json' \
        -H "x-request-id: $rid" "http://127.0.0.1:$port/v1/chat/completions" -d "$body" > /dev/null 2>&1 &
    fi
    _SCN_LOAD_COPIES+=("$copy"); _SCN_LOAD_PIDS+=("$!")
  done
  if [ -n "$mode" ]; then
    log "holding $n replenishing request loops on $copy ($nw-word requests, max_tokens $nt, each re-sent as it completes; sent to its Service, not through the gateway)"
  else
    log "holding $n requests open on $copy (sent to its Service, not through the gateway)"
  fi
}

release_busy() {
  local copy="${1:-}" i keep_c=() keep_p=() stopped=0
  [ "$#" -eq 1 ] || die "usage: release_busy <copy>"
  case "$copy" in copy-a|copy-b) ;; *) _scn_sim "$copy" ;; esac
  for i in ${_SCN_LOAD_PIDS[@]+"${!_SCN_LOAD_PIDS[@]}"}; do
    if [ "${_SCN_LOAD_COPIES[$i]}" = "$copy" ]; then
      kill "${_SCN_LOAD_PIDS[$i]}" 2>/dev/null || true
      wait "${_SCN_LOAD_PIDS[$i]}" 2>/dev/null || true
      stopped=$(( stopped + 1 ))
    else
      keep_c+=("${_SCN_LOAD_COPIES[$i]}"); keep_p+=("${_SCN_LOAD_PIDS[$i]}")
    fi
  done
  _SCN_LOAD_COPIES=(${keep_c[@]+"${keep_c[@]}"}); _SCN_LOAD_PIDS=(${keep_p[@]+"${keep_p[@]}"})
  log "stopped $stopped held request(s) on $copy; it still works through what it already queued"
}

# _scn_get <port> <path> <what>: GET 127.0.0.1:<port><path>; die naming <what>.
_scn_get() {
  curl -sf --max-time "$SCN_HTTP_MAX_SECONDS" "http://127.0.0.1:$1$2" ||
    die "cannot read $3 (GET $2 on 127.0.0.1:$1)"
}

# _scn_kinference_metrics: Kinference's admin /metrics page.
_scn_kinference_metrics() {
  local port
  port="$(_scn_port admin)" || exit 1
  _scn_get "$port" /metrics "Kinference's metrics on its admin port"
}

# _scn_metric <name> [label-fragment]...: from a metrics page on stdin, the
# value of the first sample of <name> whose labels contain every fragment.
# Returns 1 when there is none: no default.
_scn_metric() {
  local name="$1" v
  shift
  v="$(SCN_FRAGS="$(printf '%s\n' "$@")" awk -v n="$name" '
    BEGIN { nf = split(ENVIRON["SCN_FRAGS"], f, "\n") }
    /^#/ { next }
    {
      m = $1; base = m; sub(/\{.*/, "", base)
      if (base != n) next
      for (i = 1; i <= nf; i++) if (f[i] != "" && index(m, f[i]) == 0) next
      print $2; exit
    }')"
  [ -n "$v" ] || return 1
  printf '%s\n' "$v"
}

# _scn_pods <copy>: the copy's pods as kubectl's JSON list.
_scn_pods() {
  kubectl --context "$_SCN_CTX" get pods -n "$NAMESPACE" -l "app.kubernetes.io/name=$1" -o json ||
    die "cannot list the pods of $1 in namespace $NAMESPACE (context $_SCN_CTX)"
}

# _scn_copy_ip <copy>: the IP of the copy's one pod.
_scn_copy_ip() {
  local pods ip
  pods="$(_scn_pods "$1")" || exit 1
  ip="$(jq -r 'if (.items | length) == 1 then (.items[0].status.podIP // "") else "" end' <<<"$pods")" ||
    die "cannot read the pods of $1"
  [ -n "$ip" ] || die "$1 does not have exactly one pod with an IP in namespace $NAMESPACE; see: kubectl -n $NAMESPACE get pods -l app.kubernetes.io/name=$1"
  printf '%s\n' "$ip"
}

# _scn_queue_mean <copy> <ip> [model]: Kinference's queue mean for the copy,
# in its series for <model> (default MODEL_NAME).
_scn_queue_mean() {
  local page model="${3:-}" v
  if [ -z "$model" ]; then model="$(_scn_model)" || exit 1; fi
  page="$(_scn_kinference_metrics)" || exit 1
  v="$(_scn_metric kinference_worker_queued_prompts_mean30s "model=\"$model\"" "worker=\"$2:$SCN_COPY_PORT\"" <<<"$page")" ||
    die "Kinference reports no kinference_worker_queued_prompts_mean30s for $1 (model=\"$model\", worker=\"$2:$SCN_COPY_PORT\"): it has not scraped that copy"
  printf '%s\n' "$v"
}

# _scn_side <value> <threshold>: above or below.
_scn_side() {
  if awk -v v="$1" -v t="$2" 'BEGIN { exit !(v + 0 > t + 0) }'; then echo above; else echo below; fi
}

# _scn_queue_args <copy> <side> <threshold> [model]: validate the shared
# arguments (with a model, <copy> may be any forwarded simulator).
_scn_queue_args() {
  _scn_idle_target "$1" "${4:-}"
  case "$2" in above|below) ;; *) die "queue side must be above or below, not '$2'" ;; esac
  [[ "$3" =~ ^[0-9]+([.][0-9]+)?$ ]] || die "queue threshold '$3' must be a number"
}

# _scn_queue_pair <copy> <ip> <threshold> [model]: two reads SCN_SETTLE_SECONDS
# apart, printed as "<v1> <v2> <side1> <side2>".
_scn_queue_pair() {
  local v1 v2 s1 s2
  v1="$(_scn_queue_mean "$1" "$2" "${4:-}")" || exit 1
  sleep "$SCN_SETTLE_SECONDS"
  v2="$(_scn_queue_mean "$1" "$2" "${4:-}")" || exit 1
  s1="$(_scn_side "$v1" "$3")" || exit 1
  s2="$(_scn_side "$v2" "$3")" || exit 1
  printf '%s %s %s %s\n' "$v1" "$v2" "$s1" "$s2"
}

wait_queue_settled() {
  local copy="${1:-}" side="${2:-}" thr="${3:-}" timeout="${4:-}" model="${5:-}" ip deadline now pair v1 v2 s1 s2 reached=0 result
  [ "$#" -eq 4 ] || [ "$#" -eq 5 ] || die "usage: wait_queue_settled <copy> <above|below> <threshold> <timeout-seconds> [model]"
  _scn_queue_args "$copy" "$side" "$thr" "$model"
  [[ "$timeout" =~ ^[0-9]+$ ]] || die "wait_queue_settled: timeout '$timeout' must be a whole number of seconds"
  ip="$(_scn_copy_ip "$copy")" || exit 1
  now="$(date +%s)" || die "cannot read the time"
  deadline=$(( now + timeout ))
  while :; do
    pair="$(_scn_queue_pair "$copy" "$ip" "$thr" "$model")" || exit 1
    read -r v1 v2 s1 s2 <<<"$pair"
    if [ "$s1" = "$side" ] && [ "$s2" = "$side" ]; then result=settled; break; fi
    if [ "$s1" = "$side" ] || [ "$s2" = "$side" ]; then reached=1; fi
    now="$(date +%s)" || die "cannot read the time"
    if [ "$now" -ge "$deadline" ]; then
      if [ "$reached" = 1 ]; then result=changed; else result=timeout; fi
      break
    fi
    sleep "$SCN_POLL_SECONDS"
  done
  log "$copy queue mean (Kinference): $v1 then $v2, ${SCN_SETTLE_SECONDS}s apart; wanted $side $thr: $result"
  echo "$result"
}

queue_still() {
  local copy="${1:-}" side="${2:-}" thr="${3:-}" model="${4:-}" ip pair v1 v2 s1 s2 result=changed
  [ "$#" -eq 3 ] || [ "$#" -eq 4 ] || die "usage: queue_still <copy> <above|below> <threshold> [model]"
  _scn_queue_args "$copy" "$side" "$thr" "$model"
  ip="$(_scn_copy_ip "$copy")" || exit 1
  pair="$(_scn_queue_pair "$copy" "$ip" "$thr" "$model")" || exit 1
  read -r v1 v2 s1 s2 <<<"$pair"
  if [ "$s1" = "$side" ] && [ "$s2" = "$side" ]; then result=settled; fi
  log "$copy queue mean (Kinference) after the probe: $v1 then $v2; still $side $thr: $result"
  echo "$result"
}

# _scn_sim_counter <page> <copy>: vllm:prefix_cache_queries_total from a
# copy's metrics page. A labelled counter has no sample until it is first
# incremented, so on a simulator's page (it has vllm:num_requests_waiting)
# with no sample of it, it is 0. Any other page is an error.
_scn_sim_counter() {
  local v
  _scn_metric 'vllm:num_requests_waiting' <<<"$1" > /dev/null ||
    die "$2's metrics page is not a simulator's (no vllm:num_requests_waiting)"
  if v="$(_scn_metric 'vllm:prefix_cache_queries_total' <<<"$1")"; then printf '%s\n' "$v"; else echo 0; fi
}

warm() {
  local copy="${1:-}" file="${2:-}" port prompt body rid resp pt page before after q0 q1 blocks workers want ok wf nwarm
  [ "$#" -eq 2 ] || die "usage: warm <simulator> <prompt-file>"
  _scn_sim "$copy"
  wf="$(_scn_warmed_file)" || exit 1
  port="$(_scn_port "$copy")" || exit 1
  prompt="$(_scn_prompt "$file")" || exit 1
  body="$(_scn_chat_json "$prompt" "$SCN_WARM_MAX_TOKENS" false)" || exit 1
  before="$(_scn_get "$port" /metrics "$copy's metrics")" || exit 1
  q0="$(_scn_sim_counter "$before" "$copy")" || exit 1
  rid="$(_scn_request_id "warm-$copy")" || exit 1
  resp="$(curl -sf --max-time "$SCN_REQUEST_MAX_SECONDS" -H 'content-type: application/json' -H "x-request-id: $rid" \
    "http://127.0.0.1:$port/v1/chat/completions" -d "$body")" || die "warm: request $rid to $copy's Service failed"
  pt="$(jq -er '.usage.prompt_tokens | numbers' <<<"$resp")" || die "warm: $copy's answer to $rid has no usage.prompt_tokens"
  if ! grep -Fxq -- "$copy" "$wf" 2>/dev/null; then
    printf '%s\n' "$copy" >> "$wf" || die "warm: cannot write $wf"
  fi
  nwarm="$(grep -c . "$wf")" || die "warm: cannot read $wf"
  sleep "$SCN_INDEX_REFRESH_SECONDS"
  page="$(_scn_kinference_metrics)" || exit 1
  blocks="$(_scn_metric kinference_index_blocks <<<"$page")" || die "Kinference reports no kinference_index_blocks"
  workers="$(_scn_metric kinference_index_workers <<<"$page")" || die "Kinference reports no kinference_index_workers"
  after="$(_scn_get "$port" /metrics "$copy's metrics")" || exit 1
  q1="$(_scn_sim_counter "$after" "$copy")" || exit 1
  want=$(( pt / SCN_BLOCK_SIZE ))
  ok="$(awk -v b="$blocks" -v w="$workers" -v nw="$nwarm" -v want="$want" -v q0="$q0" -v q1="$q1" -v pt="$pt" \
    'BEGIN { print ((w + 0 == nw + 0 && b + 0 >= want && q1 - q0 == pt) ? "verified" : "unverified") }')" ||
    die "warm: cannot compare the readings"
  log "warm $copy: request $rid, prompt_tokens $pt; Kinference index $blocks block(s) (need at least $want) for $workers worker(s) (need $nwarm: the simulators warmed since the last reset); $copy prefix_cache_queries_total $q0 -> $q1 (need +$pt): $ok"
  echo "$ok"
}

# _scn_sims_unchanged: die unless the simulators in NAMESPACE now are the
# ones gw_open forwarded.
_scn_sims_unchanged() {
  local now
  now="$(_scn_simulators)" || exit 1
  [ "$now" = "$(printf '%s\n' "${SCN_SIMULATORS[@]}")" ] ||
    die "the playground simulators changed since gw_open (forwarded: ${SCN_SIMULATORS[*]}; now: $(tr '\n' ' ' <<<"$now")); a demo's additions were installed or removed meanwhile: run the scenario again"
}

reset_caches() {
  local c port s page w r awake=0 blocks ok=unverified wf busy=() n
  [ "$#" -eq 0 ] || die "usage: reset_caches"
  [ "${#SCN_SIMULATORS[@]}" -gt 0 ] || die "reset_caches: no simulators are forwarded: call gw_open <kube-context> first"
  wf="$(_scn_warmed_file)" || exit 1
  _scn_sims_unchanged
  n="${#SCN_SIMULATORS[@]}"
  for c in "${SCN_SIMULATORS[@]}"; do
    port="$(_scn_port "$c")" || exit 1
    page="$(_scn_get "$port" /metrics "$c's metrics")" || exit 1
    w="$(_scn_metric 'vllm:num_requests_waiting' <<<"$page")" || die "$c's metrics have no vllm:num_requests_waiting"
    r="$(_scn_metric 'vllm:num_requests_running' <<<"$page")" || die "$c's metrics have no vllm:num_requests_running"
    if ! awk -v w="$w" -v r="$r" 'BEGIN { exit !(w + 0 == 0 && r + 0 == 0) }'; then
      busy+=("$c (waiting $w, running $r)")
    fi
  done
  if [ "${#busy[@]}" -gt 0 ]; then
    die "reset_caches: not resetting every simulator's cache while some have requests: ${busy[*]}. Another scenario may be using the cluster; reset_caches never stops its load. Wait until it finishes, then run this again"
  fi
  : > "$wf" || die "reset_caches: cannot write $wf"
  for c in "${SCN_SIMULATORS[@]}"; do
    port="$(_scn_port "$c")" || exit 1
    curl -sf -X POST --max-time "$SCN_HTTP_MAX_SECONDS" "http://127.0.0.1:$port/sleep" > /dev/null ||
      die "reset_caches: POST /sleep on $c failed (the simulator needs --enable-sleep-mode and VLLM_SERVER_DEV_MODE=1)"
    curl -sf -X POST --max-time "$SCN_HTTP_MAX_SECONDS" "http://127.0.0.1:$port/wake_up" > /dev/null ||
      die "reset_caches: POST /wake_up on $c failed"
    s="$(_scn_get "$port" /is_sleeping "whether $c is asleep")" || exit 1
    if jq -e '.is_sleeping == false' <<<"$s" > /dev/null 2>&1; then awake=$(( awake + 1 )); fi
  done
  sleep "$SCN_INDEX_REFRESH_SECONDS"
  page="$(_scn_kinference_metrics)" || exit 1
  blocks="$(_scn_metric kinference_index_blocks <<<"$page")" || die "Kinference reports no kinference_index_blocks"
  if [ "$awake" = "$n" ] && awk -v b="$blocks" 'BEGIN { exit !(b + 0 == 0) }'; then ok=verified; fi
  log "reset_caches: $awake of $n simulators awake after sleep and wake_up (${SCN_SIMULATORS[*]}); Kinference index $blocks block(s) (need 0): $ok"
  echo "$ok"
}

sims_membership() {
  local s pods all="[]"
  [ "$#" -gt 0 ] || die "usage: sims_membership <simulator>..."
  for s in "$@"; do
    pods="$(_scn_pods "$s")" || exit 1
    all="$(jq -c --argjson p "$pods" '. + [$p.items[] | {name: .metadata.name, uid: .metadata.uid,
      restarts: [.status.containerStatuses[]?.restartCount], ip: .status.podIP}]' <<<"$all")" ||
      die "cannot read the pods of $s"
  done
  jq -c 'sort_by(.name)' <<<"$all" || die "cannot sort the simulators' pods"
}

copies_membership() { sims_membership copy-a copy-b; }
