#!/usr/bin/env bash
# The idle wait and the simulators' log checks. Sourced by
# lib/scenario.sh (its constants, forwards and helpers, and
# lib/scenario_measure.sh's metric readers); do not source or execute it on
# its own. Both only read the forwards gw_open opened, so they can run in $(...).
#
#   wait_idle <copy> <timeout-seconds> [model]
#       settled | changed | timeout. With <model>, <copy> may be any
#       simulator gw_open forwarded (SCN_SIMULATORS), and Kinference's queue
#       series is read for that model (a demo simulator serving its own
#       model); without it, one of routing-policy's copies and MODEL_NAME.
#       Idle means nothing at all on the copy:
#       its own vllm:num_requests_waiting and vllm:num_requests_running are 0
#       and Kinference's kinference_worker_queued_prompts_mean30s for it is
#       0, on two reads SCN_SETTLE_SECONDS apart (settled). When the time is
#       up: changed if some read was idle but the pair was not, else timeout.
#       Use it before any step that needs the copies idle (the cache steps,
#       the start of a scenario); wait_queue_settled ... below <threshold>
#       is the policy's view (a copy Kinference will not drop) and is not idle.
#
#   idle_still <simulator> <model>
#       settled | changed: one more read pair, right after a probe, with
#       wait_idle's idle test. settled only when both reads are idle.
#
#   provider_saw <request-id> <since>
#       absent | present | uncovered: whether the provider stand-in received
#       the request, from its --log-http log. <since> is a UTC time YYYY-MM-DDTHH:MM:SSZ taken
#       before the probe was sent. The check:
#         1. the stand-in has exactly one pod, running since before <since>
#            (a restart would lose the probe's log lines);
#         2. a marker request with id <request-id>-marker is sent straight to
#            the stand-in's Service, as coverage and positive control;
#         3. that pod's log since <since> must show "X-Request-Id: <marker>";
#            then "X-Request-Id: <request-id>" there means present, its
#            absence means absent.
#       Any of 1 to 3 failing is uncovered: the log cannot show absence, and
#       the caller must make its step inconclusive, never a pass.
#
#   provider_marker_id <label>
#       a fresh marker id, kpg-mark-<32 random hex digits>-<label>: no
#       request id (send's kpg-<time>-<8 hex>-<id>) can contain one, nor one
#       contain another
#   provider_mark <marker-id>
#       send one marker request straight to the stand-in's Service; returns 1
#       (logging it) if it failed. A marker that was not sent is simply
#       missing from the log, which provider_bracket reports as uncovered.
#   sim_mark <simulator> <marker-id> [model]
#       the same, straight to any simulator gw_open forwarded (a copy, or a
#       demo's), asking for <model> (default MODEL_NAME: a demo simulator
#       answers only its own); provider_mark is sim_mark for the provider stand-in. It
#       waits for the marker's response, so the marker is logged before the
#       caller goes on.
#   sim_bracket <simulator> <request-id> <before-marker> <after-marker> <since>
#       provider_bracket's check on that simulator's log (its one pod in
#       NAMESPACE, labelled app.kubernetes.io/name=<simulator>), for a step
#       that claims the request never reached it. A copy carrying a hold logs
#       a great deal and its log rotates, so a marker after the request alone
#       is no coverage there either.
#   provider_bracket <request-id> <before-marker> <after-marker> <since>
#       absent | present | uncovered: the stricter form of provider_saw, for
#       a step that claims the stand-in received nothing. The caller takes
#       <since>, sends <before-marker> (provider_mark), sends the request,
#       then sends <after-marker>. Then: the stand-in's one pod must be
#       running since before <since>; its log since <since> is read; ids
#       match exactly ("X-Request-Id: <id>"), never as substrings.
#         present: the request id is anywhere in the log (it was dispatched);
#         absent: both markers are there, the before marker first, and the
#           request id is not: the log covers the whole window around it;
#         uncovered: anything else, e.g. a marker missing because the log
#           rotated or a marker failed. A marker after the request alone
#           is not coverage.
#
#   decision_outcomes
#       every kinference_policy_decisions_total sample on Kinference's admin
#       /metrics, "<series> <value>" per line, sorted (none: nothing). A
#       decision-outcome counter over all of Kinference's traffic, to show
#       next to a step (scn_decision_delta); never a per-request receipt.

# _scn_idle_read <copy> <port> <ip> [model]: "<waiting> <running> <mean> <idle|busy>".
_scn_idle_read() {
  local page w r m state=busy
  page="$(_scn_get "$2" /metrics "$1's metrics")" || exit 1
  w="$(_scn_metric 'vllm:num_requests_waiting' <<<"$page")" || die "$1's metrics have no vllm:num_requests_waiting"
  r="$(_scn_metric 'vllm:num_requests_running' <<<"$page")" || die "$1's metrics have no vllm:num_requests_running"
  m="$(_scn_queue_mean "$1" "$3" "${4:-}")" || exit 1
  if awk -v w="$w" -v r="$r" -v m="$m" 'BEGIN { exit !(w + 0 == 0 && r + 0 == 0 && m + 0 == 0) }'; then state=idle; fi
  printf '%s %s %s %s\n' "$w" "$r" "$m" "$state"
}

# _scn_idle_target <copy> [model]: die unless <copy> is a copy (no model)
# or a forwarded simulator (with a model).
_scn_idle_target() {
  if [ -n "${2:-}" ]; then _scn_sim "$1"; else _scn_copy "$1"; fi
}

wait_idle() {
  local copy="${1:-}" timeout="${2:-}" model="${3:-}" port ip now deadline a b reached=0 result
  local w1 r1 m1 s1 w2 r2 m2 s2
  [ "$#" -eq 2 ] || [ "$#" -eq 3 ] || die "usage: wait_idle <copy> <timeout-seconds> [model]"
  _scn_idle_target "$copy" "$model"
  [[ "$timeout" =~ ^[0-9]+$ ]] || die "wait_idle: timeout '$timeout' must be a whole number of seconds"
  port="$(_scn_port "$copy")" || exit 1
  ip="$(_scn_copy_ip "$copy")" || exit 1
  now="$(date +%s)" || die "cannot read the time"
  deadline=$(( now + timeout ))
  while :; do
    a="$(_scn_idle_read "$copy" "$port" "$ip" "$model")" || exit 1
    sleep "$SCN_SETTLE_SECONDS"
    b="$(_scn_idle_read "$copy" "$port" "$ip" "$model")" || exit 1
    read -r w1 r1 m1 s1 <<<"$a"
    read -r w2 r2 m2 s2 <<<"$b"
    if [ "$s1" = idle ] && [ "$s2" = idle ]; then result=settled; break; fi
    if [ "$s1" = idle ] || [ "$s2" = idle ]; then reached=1; fi
    now="$(date +%s)" || die "cannot read the time"
    if [ "$now" -ge "$deadline" ]; then
      if [ "$reached" = 1 ]; then result=changed; else result=timeout; fi
      break
    fi
    sleep "$SCN_POLL_SECONDS"
  done
  log "$copy idle check: waiting $w1 then $w2, running $r1 then $r2 (the copy); queue mean $m1 then $m2 (Kinference); ${SCN_SETTLE_SECONDS}s apart: $result"
  echo "$result"
}

idle_still() {
  local sim="${1:-}" model="${2:-}" port ip a b result=changed
  local w1 r1 m1 s1 w2 r2 m2 s2
  [ "$#" -eq 2 ] && [ -n "$model" ] || die "usage: idle_still <simulator> <model>"
  _scn_sim "$sim"
  port="$(_scn_port "$sim")" || exit 1
  ip="$(_scn_copy_ip "$sim")" || exit 1
  a="$(_scn_idle_read "$sim" "$port" "$ip" "$model")" || exit 1
  sleep "$SCN_SETTLE_SECONDS"
  b="$(_scn_idle_read "$sim" "$port" "$ip" "$model")" || exit 1
  read -r w1 r1 m1 s1 <<<"$a"
  read -r w2 r2 m2 s2 <<<"$b"
  if [ "$s1" = idle ] && [ "$s2" = idle ]; then result=settled; fi
  log "$sim idle after the request: waiting $w1 then $w2, running $r1 then $r2 (the simulator); queue mean $m1 then $m2 (Kinference); ${SCN_SETTLE_SECONDS}s apart: $result"
  echo "$result"
}

# _scn_log_has <log-text> <id>: the log has "X-Request-Id: <id>" exactly.
_scn_log_has() {
  awk -v id="$2" '{ for (i = 1; i < NF; i++) if ($i == "X-Request-Id:" && $(i + 1) == id) f = 1 } END { exit !f }' <<<"$1"
}

# _scn_log_target <simulator>: "<namespace> <app-name>" for the simulator
# whose log a bracket reads: provider is the provider stand-in in its
# namespace, anything else a simulator gw_open forwarded, in NAMESPACE.
_scn_log_target() {
  if [ "$1" = provider ]; then
    printf '%s %s\n' "$NAMESPACE$OWN_PROVIDER_NS_SUFFIX" "$SCN_PROVIDER_SERVICE"
  else
    _scn_sim "$1"
    printf '%s %s\n' "$NAMESPACE" "$1"
  fi
}

# _scn_log_pod <what> <namespace> <app-name> <label> <since>: the one pod
# (labelled app.kubernetes.io/name=<app-name>), running since before
# <since>; prints nothing (logging why, as <what>) when its log may not
# cover <since>: not exactly one running pod, or a container started after
# it (a restart loses log lines). <label> names it in messages.
_scn_log_pod() {
  local what="$1" pns="$2" app="$3" label="$4" since="$5" pods pod started
  pods="$(kubectl --context "$_SCN_CTX" get pods -n "$pns" -l "app.kubernetes.io/name=$app" -o json)" ||
    die "cannot list $label's pods in namespace $pns (context $_SCN_CTX)"
  pod="$(jq -r 'if (.items | length) == 1 then .items[0].metadata.name else "" end' <<<"$pods")" ||
    die "cannot read $label's pods"
  started="$(jq -r '.items[0].status.containerStatuses[0].state.running.startedAt // ""' <<<"$pods")" ||
    die "cannot read $label's pods"
  if [ -z "$pod" ] || [ -z "$started" ]; then
    log "$what: uncovered: $label does not have exactly one running pod in $pns"
    return 0
  fi
  if [[ "$started" > "$since" ]]; then
    log "$what: uncovered: $pod's container started at $started, after $since, so its log may not cover the probe"
    return 0
  fi
  printf '%s\n' "$pod"
}

# _scn_since_check <what> <since>: die unless <since> is a UTC time.
_scn_since_check() {
  [[ "$2" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]] ||
    die "$1: since '$2' must be a UTC time like 2026-11-25T03:09:33Z (date -u +%Y-%m-%dT%H:%M:%SZ)"
}

# _scn_id_check <what> <id>: die unless <id> is a request id's characters.
_scn_id_check() {
  [[ "$2" =~ ^[A-Za-z0-9._-]+$ ]] || die "$1: request id '$2' must be letters, digits, '.', '_' or '-'"
}

provider_saw() {
  local rid="${1:-}" since="${2:-}" pns port pod marker body logs
  [ "$#" -eq 2 ] || die "usage: provider_saw <request-id> <since: YYYY-MM-DDTHH:MM:SSZ>"
  _scn_id_check provider_saw "$rid"
  _scn_since_check provider_saw "$since"
  pns="$NAMESPACE$OWN_PROVIDER_NS_SUFFIX"
  port="$(_scn_port provider)" || exit 1
  pod="$(_scn_log_pod "provider_saw $rid" "$pns" "$SCN_PROVIDER_SERVICE" "the provider stand-in" "$since")" || exit 1
  if [ -z "$pod" ]; then echo uncovered; return 0; fi
  marker="$rid-marker"
  body="$(_scn_chat_json "provider stand-in marker" 1 false)" || exit 1
  if ! curl -sf --max-time "$SCN_REQUEST_MAX_SECONDS" -H 'content-type: application/json' -H "x-request-id: $marker" \
    "http://127.0.0.1:$port/v1/chat/completions" -d "$body" > /dev/null; then
    log "provider_saw $rid: uncovered: the marker request $marker to the provider stand-in's Service failed"
    echo uncovered; return 0
  fi
  sleep "$SCN_PROVIDER_LOG_SECONDS"
  if ! logs="$(kubectl --context "$_SCN_CTX" logs -n "$pns" "pod/$pod" --since-time="$since")"; then
    log "provider_saw $rid: uncovered: cannot read $pod's log since $since"
    echo uncovered; return 0
  fi
  if ! _scn_log_has "$logs" "$marker"; then
    log "provider_saw $rid: uncovered: the marker $marker is not in $pod's log since $since, so the log cannot show absence"
    echo uncovered; return 0
  fi
  if _scn_log_has "$logs" "$rid"; then
    log "provider_saw $rid: present: $pod's log since $since shows X-Request-Id: $rid (marker $marker found)"
    echo present
  else
    log "provider_saw $rid: absent: $pod's log since $since has the marker $marker but not $rid"
    echo absent
  fi
}

provider_marker_id() {
  local label="${1:-}" r
  [ "$#" -eq 1 ] && [[ "$label" =~ ^[A-Za-z0-9._-]+$ ]] ||
    die "usage: provider_marker_id <label> (letters, digits, '.', '_' or '-')"
  r="$(od -An -N16 -tx1 /dev/urandom | tr -d ' \n')" || die "cannot read /dev/urandom for a marker id"
  [[ "$r" =~ ^[0-9a-f]{32}$ ]] || die "cannot read 16 random bytes for a marker id (got '$r')"
  printf 'kpg-mark-%s-%s\n' "$r" "$label"
}

# _scn_mark <what> <simulator> <label> <marker-id> [model]: one marker
# request straight to the simulator's Service; returns 1 (logging it) if it failed.
_scn_mark() {
  local what="$1" sim="$2" label="$3" id="$4" port body
  _scn_id_check "$what" "$id"
  port="$(_scn_port "$sim")" || exit 1
  body="$(_scn_chat_json "$label marker" 1 false "${5:-}")" || exit 1
  if ! curl -sf --max-time "$SCN_REQUEST_MAX_SECONDS" -H 'content-type: application/json' -H "x-request-id: $id" \
    "http://127.0.0.1:$port/v1/chat/completions" -d "$body" > /dev/null; then
    log "$what: the marker request $id to $label's Service failed"
    return 1
  fi
  log "$what: sent the marker $id straight to $label's Service"
}

provider_mark() {
  [ "$#" -eq 1 ] || die "usage: provider_mark <marker-id>"
  _scn_mark provider_mark provider "the provider stand-in" "$1"
}

sim_mark() {
  [ "$#" -eq 2 ] || [ "$#" -eq 3 ] || die "usage: sim_mark <simulator> <marker-id> [model]"
  _scn_sim "$1"
  _scn_mark sim_mark "$1" "$1" "$2" "${3:-}"
}

# _scn_log_line <log-text> <id>: the number of the first line with
# "X-Request-Id: <id>" exactly, or 0.
_scn_log_line() {
  awk -v id="$2" '{ for (i = 1; i < NF; i++) if ($i == "X-Request-Id:" && $(i + 1) == id) { print NR; f = 1; exit } }
    END { if (!f) print 0 }' <<<"$1"
}

# _scn_bracket <fn> <simulator> <request-id> <before> <after> <since>:
# provider_bracket and sim_bracket, for the simulator _scn_log_target names.
_scn_bracket() {
  local fn="$1" sim="$2" rid="$3" before="$4" after="$5" since="$6" target pns app label pod logs lb la lr what
  _scn_id_check "$fn" "$rid"; _scn_id_check "$fn" "$before"; _scn_id_check "$fn" "$after"
  _scn_since_check "$fn" "$since"
  [ "$rid" != "$before" ] && [ "$rid" != "$after" ] && [ "$before" != "$after" ] ||
    die "$fn: the request id and the two markers must all differ"
  target="$(_scn_log_target "$sim")" || exit 1
  read -r pns app <<<"$target"
  label="$sim"
  if [ "$sim" = provider ]; then label="the provider stand-in"; fi
  what="$fn $rid"
  pod="$(_scn_log_pod "$what" "$pns" "$app" "$label" "$since")" || exit 1
  if [ -z "$pod" ]; then echo uncovered; return 0; fi
  sleep "$SCN_PROVIDER_LOG_SECONDS"
  if ! logs="$(kubectl --context "$_SCN_CTX" logs -n "$pns" "pod/$pod" --since-time="$since")"; then
    log "$what: uncovered: cannot read $pod's log since $since"
    echo uncovered; return 0
  fi
  lb="$(_scn_log_line "$logs" "$before")" || die "cannot search $pod's log"
  la="$(_scn_log_line "$logs" "$after")" || die "cannot search $pod's log"
  lr="$(_scn_log_line "$logs" "$rid")" || die "cannot search $pod's log"
  if [ "$lr" -gt 0 ]; then
    log "$what: present: $pod's log since $since shows X-Request-Id: $rid (line $lr; markers at lines $lb and $la)"
    echo present
  elif [ "$lb" -gt 0 ] && [ "$la" -gt "$lb" ]; then
    log "$what: absent: $pod's log since $since has $before (line $lb) then $after (line $la), and not $rid"
    echo absent
  else
    log "$what: uncovered: $pod's log since $since does not hold $before and then $after (lines $lb and $la; 0 is missing), so it cannot show absence"
    echo uncovered
  fi
}

provider_bracket() {
  [ "$#" -eq 4 ] || die "usage: provider_bracket <request-id> <before-marker> <after-marker> <since: YYYY-MM-DDTHH:MM:SSZ>"
  _scn_bracket provider_bracket provider "$@"
}

sim_bracket() {
  [ "$#" -eq 5 ] || die "usage: sim_bracket <simulator> <request-id> <before-marker> <after-marker> <since: YYYY-MM-DDTHH:MM:SSZ>"
  _scn_bracket sim_bracket "$@"
}

decision_outcomes() {
  local page
  [ "$#" -eq 0 ] || die "usage: decision_outcomes"
  page="$(_scn_kinference_metrics)" || exit 1
  awk '$1 ~ /^kinference_policy_decisions_total(\{|$)/ { print $1, $2 }' <<<"$page" | sort ||
    die "cannot read kinference_policy_decisions_total from Kinference's metrics"
}
