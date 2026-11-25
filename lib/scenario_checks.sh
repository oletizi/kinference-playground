#!/usr/bin/env bash
# The idle wait and the provider stand-in's log check. Sourced by
# lib/scenario.sh (its constants, forwards and helpers, and
# lib/scenario_measure.sh's metric readers); do not source or execute it on
# its own. Both only read the forwards gw_open opened, so they can run in $(...).
#
#   wait_idle <copy> <timeout-seconds>
#       settled | changed | timeout. Idle means nothing at all on the copy:
#       its own vllm:num_requests_waiting and vllm:num_requests_running are 0
#       and Kinference's kinference_worker_queued_prompts_mean30s for it is
#       0, on two reads SCN_SETTLE_SECONDS apart (settled). When the time is
#       up: changed if some read was idle but the pair was not, else timeout.
#       Use it before any step that needs the copies idle (the cache steps,
#       the start of a scenario); wait_queue_settled ... below <threshold>
#       is the policy's view (a copy Kinference will not drop) and is not idle.
#
#   provider_saw <request-id> <since>
#       absent | present | uncovered: whether the provider stand-in received
#       the request, from its --log-http log (Task 1's ATTRIBUTION_SOURCE for
#       the provider). <since> is a UTC time YYYY-MM-DDTHH:MM:SSZ taken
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

# _scn_idle_read <copy> <port> <ip>: "<waiting> <running> <mean> <idle|busy>".
_scn_idle_read() {
  local page w r m state=busy
  page="$(_scn_get "$2" /metrics "$1's metrics")" || exit 1
  w="$(_scn_metric 'vllm:num_requests_waiting' <<<"$page")" || die "$1's metrics have no vllm:num_requests_waiting"
  r="$(_scn_metric 'vllm:num_requests_running' <<<"$page")" || die "$1's metrics have no vllm:num_requests_running"
  m="$(_scn_queue_mean "$1" "$3")" || exit 1
  if awk -v w="$w" -v r="$r" -v m="$m" 'BEGIN { exit !(w + 0 == 0 && r + 0 == 0 && m + 0 == 0) }'; then state=idle; fi
  printf '%s %s %s %s\n' "$w" "$r" "$m" "$state"
}

wait_idle() {
  local copy="${1:-}" timeout="${2:-}" port ip now deadline a b reached=0 result
  local w1 r1 m1 s1 w2 r2 m2 s2
  [ "$#" -eq 2 ] || die "usage: wait_idle <copy> <timeout-seconds>"
  _scn_copy "$copy"
  [[ "$timeout" =~ ^[0-9]+$ ]] || die "wait_idle: timeout '$timeout' must be a whole number of seconds"
  port="$(_scn_port "$copy")" || exit 1
  ip="$(_scn_copy_ip "$copy")" || exit 1
  now="$(date +%s)" || die "cannot read the time"
  deadline=$(( now + timeout ))
  while :; do
    a="$(_scn_idle_read "$copy" "$port" "$ip")" || exit 1
    sleep "$SCN_SETTLE_SECONDS"
    b="$(_scn_idle_read "$copy" "$port" "$ip")" || exit 1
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

# _scn_log_has <log-text> <id>: the log has "X-Request-Id: <id>" exactly.
_scn_log_has() {
  awk -v id="$2" '{ for (i = 1; i < NF; i++) if ($i == "X-Request-Id:" && $(i + 1) == id) f = 1 } END { exit !f }' <<<"$1"
}

provider_saw() {
  local rid="${1:-}" since="${2:-}" pns port pods pod started marker body logs
  [ "$#" -eq 2 ] || die "usage: provider_saw <request-id> <since: YYYY-MM-DDTHH:MM:SSZ>"
  [[ "$rid" =~ ^[A-Za-z0-9._-]+$ ]] || die "provider_saw: request id '$rid' must be letters, digits, '.', '_' or '-'"
  [[ "$since" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]] ||
    die "provider_saw: since '$since' must be a UTC time like 2026-11-25T03:09:33Z (date -u +%Y-%m-%dT%H:%M:%SZ)"
  pns="$NAMESPACE$OWN_PROVIDER_NS_SUFFIX"
  port="$(_scn_port provider)" || exit 1
  pods="$(kubectl --context "$_SCN_CTX" get pods -n "$pns" -l "app.kubernetes.io/name=$SCN_PROVIDER_SERVICE" -o json)" ||
    die "cannot list the provider stand-in's pods in namespace $pns (context $_SCN_CTX)"
  pod="$(jq -r 'if (.items | length) == 1 then .items[0].metadata.name else "" end' <<<"$pods")" ||
    die "cannot read the provider stand-in's pods"
  started="$(jq -r '.items[0].status.containerStatuses[0].state.running.startedAt // ""' <<<"$pods")" ||
    die "cannot read the provider stand-in's pods"
  if [ -z "$pod" ] || [ -z "$started" ]; then
    log "provider_saw $rid: uncovered: the provider stand-in does not have exactly one running pod in $pns"
    echo uncovered; return 0
  fi
  if [[ "$started" > "$since" ]]; then
    log "provider_saw $rid: uncovered: $pod's container started at $started, after $since, so its log may not cover the probe"
    echo uncovered; return 0
  fi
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
