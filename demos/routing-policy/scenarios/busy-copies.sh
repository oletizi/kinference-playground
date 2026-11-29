#!/usr/bin/env bash
# busy-copies: how the example policy's avoid-busy-replicas exclusion changes where a
# research request goes. Run it with: just demo routing-policy run busy-copies
#
#   1. Both copies idle: a research request is served locally.
#   2. The copy that served request 1 is made busy (queue above 2): the next
#      request goes to the other copy.
#   3. Both copies busy: the request is refused (HTTP 403) naming the rule,
#      and the provider stand-in receives nothing.
#   4. Load removed: requests are served again.
#
# Every step is a required check. Busy means observed busy: Kinference's
# queue signal settles above 2 before the probe and is still there after it
# (wait_queue_settled, queue_still); the other copy's side is checked the
# same way. Any change around the probe makes the step inconclusive. Where
# the destination comes from is lib/scenario.sh's attribution: the response
# itself, never the expectation.
#
# Usage: busy-copies.sh <kube-context>

source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/prelude.sh"
trap scn_cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

PROBE="$SCN_PROMPTS/probe.txt"
THR="$SCN_QUEUE_THRESHOLD"
TENANT=research

scn_header busy-copies "$SCN_CTX"
gw_open "$SCN_CTX"
ia="$(wait_idle copy-a "$SCN_IDLE_TIMEOUT")" || exit 1
ib="$(wait_idle copy-b "$SCN_IDLE_TIMEOUT")" || exit 1

echo "-- step 1: both copies idle"
pre=("copy-a idle=$ia" "copy-b idle=$ib")
scn_pre_line "${pre[@]}"
s1="$(send step-1 "$TENANT" "$PROBE")" || exit 1
v1="$(scn_verdict local "$s1" "${pre[@]}")" || exit 1
why="$(scn_why "neither copy had more than $THR queued prompts, so neither was dropped, and the research rule considers only local copies" "${pre[@]}")" || exit 1
scn_step "$v1" 1 "a local copy (copy-a or copy-b)" "$s1" "$why" policy-reading
scn_required "busy-copies step 1: both copies idle, a research request is served locally" "$v1"

echo "-- step 2: the copy that served step 1 made busy"
busy="$(scn_served_copy "$s1")" || exit 1
held=()
if [ "$busy" = unknown ]; then
  v2=inconclusive
  echo "[inconclusive] step 2: not run: step 1 has no evidence of which copy served it, so the copy to make busy is unknown"
else
  other="$(scn_other_copy "$busy")" || exit 1
  hold_busy "$busy" "$SCN_BUSY_REQUESTS"
  held+=("$busy")
  b_pre="$(wait_queue_settled "$busy" above "$THR" "$SCN_BUSY_SETTLE_TIMEOUT")" || exit 1
  o_pre="$(wait_queue_settled "$other" below "$THR" "$SCN_BELOW_SETTLE_TIMEOUT")" || exit 1
  s2="$(send step-2 "$TENANT" "$PROBE")" || exit 1
  b_post="$(queue_still "$busy" above "$THR")" || exit 1
  o_post="$(queue_still "$other" below "$THR")" || exit 1
  pre=("$busy above $THR before=$b_pre" "$other at or below $THR before=$o_pre"
    "$busy above $THR after=$b_post" "$other at or below $THR after=$o_post")
  scn_pre_line "${pre[@]}"
  v2="$(scn_verdict "$other" "$s2" "${pre[@]}")" || exit 1
  why="$(scn_why "$busy had more than $THR queued prompts, so avoid-busy-replicas dropped it; $other did not, so it was the only copy left" "${pre[@]}")" || exit 1
  scn_step "$v2" 2 "$other (the copy step 1 did not use)" "$s2" "$why" policy-reading
fi
scn_required "busy-copies step 2: the copy step 1 used is busy, the request goes to the other copy" "$v2"

echo "-- step 3: both copies busy"
for c in copy-a copy-b; do
  case " ${held[*]-} " in *" $c "*) ;; *) hold_busy "$c" "$SCN_BUSY_REQUESTS"; held+=("$c") ;; esac
done
a_pre="$(wait_queue_settled copy-a above "$THR" "$SCN_BUSY_SETTLE_TIMEOUT")" || exit 1
b_pre="$(wait_queue_settled copy-b above "$THR" "$SCN_BUSY_SETTLE_TIMEOUT")" || exit 1
since="$(date -u +%Y-%m-%dT%H:%M:%SZ)" || die "cannot read the time"
s3="$(send step-3 "$TENANT" "$PROBE")" || exit 1
a_post="$(queue_still copy-a above "$THR")" || exit 1
b_post="$(queue_still copy-b above "$THR")" || exit 1
rid3="$(jq -er '.request_id' <<<"$s3")" || die "step 3: the send result has no request id"
prov="$(provider_saw "$rid3" "$since")" || exit 1
pre=("copy-a above $THR before=$a_pre" "copy-b above $THR before=$b_pre"
  "copy-a above $THR after=$a_post" "copy-b above $THR after=$b_post")
scn_pre_line "${pre[@]}"
echo "  provider stand-in log for $rid3: $prov (absent: it received nothing; uncovered: its log cannot show that)"
v3="$(scn_verdict "refused:$SCN_RESEARCH_RULE" "$s3" "${pre[@]}")" || exit 1
v3="$(scn_provider_verdict "$v3" "$prov")" || exit 1
src="$(scn_source "$s3")" || exit 1
why="$(scn_why "both copies had more than $THR queued prompts, so no local copy was left and onEmpty is Reject; the research rule never considers the provider stand-in" "${pre[@]}")" || exit 1
scn_step "$v3" 3 "refused (HTTP 403) by rule $SCN_RESEARCH_RULE, nothing sent to the provider stand-in" "$s3" "$why" "$src"
scn_required "busy-copies step 3: both copies busy, the request is refused naming the rule and the provider stand-in receives nothing" "$v3"

echo "-- step 4: load removed"
release_busy copy-a
release_busy copy-b
ia="$(wait_idle copy-a "$SCN_IDLE_TIMEOUT")" || exit 1
ib="$(wait_idle copy-b "$SCN_IDLE_TIMEOUT")" || exit 1
pre=("copy-a idle=$ia" "copy-b idle=$ib")
scn_pre_line "${pre[@]}"
why="$(scn_why "the held requests were stopped and both copies worked through their queues, so neither had more than $THR queued prompts" "${pre[@]}")" || exit 1
# "Requests are served again": two requests, each must be served locally.
s41="$(send step-4.1 "$TENANT" "$PROBE")" || exit 1
v41="$(scn_verdict local "$s41" "${pre[@]}")" || exit 1
scn_step "$v41" 4.1 "a local copy (copy-a or copy-b)" "$s41" "$why" policy-reading
s42="$(send step-4.2 "$TENANT" "$PROBE")" || exit 1
v42="$(scn_verdict local "$s42" "${pre[@]}")" || exit 1
scn_step "$v42" 4.2 "a local copy (copy-a or copy-b)" "$s42" "$why" policy-reading
v4="$(scn_combine "$v41" "$v42")" || exit 1
scn_required "busy-copies step 4: load removed, requests are served again" "$v4"

rc=0
scn_summary || rc=$?
exit "$rc"
