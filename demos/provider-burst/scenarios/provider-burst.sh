#!/usr/bin/env bash
# provider-burst: local copies first, the provider stand-in when every local
# copy is busy, and fail closed for a tenant that may not use the provider.
# Run it with: just demo provider-burst run provider-burst
#
#   1. Both copies idle: a burst-app request is served by a local copy.
#   2. Both copies busy (queue above 2): a burst-app request is served by the
#      provider stand-in.
#   3. Both copies still busy: a burst-restricted request is refused (HTTP
#      403) naming the rule, and the provider stand-in receives nothing.
#
# Every step is a required check. Busy means observed busy: Kinference's
# queue signal settles above 2 right before the request and is still there
# after it (wait_queue_settled, queue_still); any change around the request
# makes the step inconclusive. Where a request went comes only from its own
# response (lib/scenario.sh's attribution). On this stack a provider-served
# response names its pod in x-inference-pod, but that header is set by the
# simulator stand-in itself; an external provider would not send it.
# "Nothing sent to the provider stand-in" is Kinference's refusal plus the
# stand-in's log bracketed by a marker before the request and one after
# (provider_bracket). Each step also shows how Kinference's decision-outcome
# counter moved; that counter covers all traffic, so it is shown, not scored.
#
# Usage: provider-burst.sh <kube-context>

source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/prelude.sh"
trap scn_cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

PROBE="$SCN_PROMPTS/probe.txt"
THR="$SCN_QUEUE_THRESHOLD"
RULE="$SCN_BURST_RULE"

# decision_line <before> <after>: the decision-outcome counter's movement.
decision_line() {
  local d
  d="$(scn_decision_delta "$1" "$2")" || exit 1
  printf "  decision outcome (kinference_policy_decisions_total): %s (a counter over all of Kinference's traffic, not a receipt for this request; shown, not scored)\n" "$d"
}

scn_header_policy provider-burst "$SCN_CTX" "provider-burst policy" "$SCN_BURST_NAME" "$SCN_BURST_SPEC_SHA256" \
  provider-burst policies/provider-burst.yaml
gw_open "$SCN_CTX"
ia="$(wait_idle copy-a "$SCN_IDLE_TIMEOUT")" || exit 1
ib="$(wait_idle copy-b "$SCN_IDLE_TIMEOUT")" || exit 1

echo "-- step 1: both copies idle"
pre=("copy-a idle=$ia" "copy-b idle=$ib")
scn_pre_line "${pre[@]}"
d0="$(decision_outcomes)" || exit 1
s1="$(send step-1 burst-app "$PROBE")" || exit 1
d1="$(decision_outcomes)" || exit 1
v1="$(scn_verdict local "$s1" "${pre[@]}")" || exit 1
why="$(scn_why "neither copy had more than $THR queued prompts, so avoid-busy-replicas dropped neither, and select takes a local copy before it considers the provider stand-in" "${pre[@]}")" || exit 1
scn_step "$v1" 1 "a local copy (copy-a or copy-b)" "$s1" "$why" policy-reading
decision_line "$d0" "$d1"
scn_required "provider-burst step 1: every copy idle, a burst-app request is served locally" "$v1"

echo "-- step 2: both copies busy"
hold_busy copy-a "$SCN_BUSY_REQUESTS"
hold_busy copy-b "$SCN_BUSY_REQUESTS"
d0="$(decision_outcomes)" || exit 1
a_pre="$(wait_queue_settled copy-a above "$THR" "$SCN_BUSY_SETTLE_TIMEOUT")" || exit 1
b_pre="$(wait_queue_settled copy-b above "$THR" "$SCN_BUSY_SETTLE_TIMEOUT")" || exit 1
s2="$(send step-2 burst-app "$PROBE")" || exit 1
a_post="$(queue_still copy-a above "$THR")" || exit 1
b_post="$(queue_still copy-b above "$THR")" || exit 1
d1="$(decision_outcomes)" || exit 1
pre=("copy-a above $THR before=$a_pre" "copy-b above $THR before=$b_pre"
  "copy-a above $THR after=$a_post" "copy-b above $THR after=$b_post")
scn_pre_line "${pre[@]}"
echo "  destination evidence: the response's x-inference-pod header. The simulator stand-in sets this header itself (a request sent straight to it returns the same header); an external provider would not send one."
v2="$(scn_verdict provider "$s2" "${pre[@]}")" || exit 1
why="$(scn_why "both copies had more than $THR queued prompts, so avoid-busy-replicas dropped both; the provider stand-in was the only candidate left, so the request burst to it" "${pre[@]}")" || exit 1
scn_step "$v2" 2 "the provider stand-in" "$s2" "$why" policy-reading
decision_line "$d0" "$d1"
scn_required "provider-burst step 2: every copy busy, a burst-app request is served by the provider stand-in" "$v2"

echo "-- step 3: both copies busy, a tenant that may not use the provider"
d0="$(decision_outcomes)" || exit 1
a_pre="$(wait_queue_settled copy-a above "$THR" "$SCN_BUSY_SETTLE_TIMEOUT")" || exit 1
b_pre="$(wait_queue_settled copy-b above "$THR" "$SCN_BUSY_SETTLE_TIMEOUT")" || exit 1
since="$(date -u +%Y-%m-%dT%H:%M:%SZ)" || die "cannot read the time"
m_before="$(provider_marker_id before-step-3)" || exit 1
m_after="$(provider_marker_id after-step-3)" || exit 1
# A marker that fails to send is missing from the log, and provider_bracket
# then reports uncovered: the step cannot pass without both.
provider_mark "$m_before" || true
s3="$(send step-3 burst-restricted "$PROBE")" || exit 1
provider_mark "$m_after" || true
a_post="$(queue_still copy-a above "$THR")" || exit 1
b_post="$(queue_still copy-b above "$THR")" || exit 1
d1="$(decision_outcomes)" || exit 1
rid3="$(jq -er '.request_id' <<<"$s3")" || die "step 3: the send result has no request id"
prov="$(provider_bracket "$rid3" "$m_before" "$m_after" "$since")" || exit 1
pre=("copy-a above $THR before=$a_pre" "copy-b above $THR before=$b_pre"
  "copy-a above $THR after=$a_post" "copy-b above $THR after=$b_post")
scn_pre_line "${pre[@]}"
echo "  provider stand-in log for $rid3, between markers $m_before and $m_after: $prov (absent: it received nothing; uncovered: the log does not hold both markers in order, so it cannot show that)"
v3="$(scn_verdict "refused:$RULE" "$s3" "${pre[@]}")" || exit 1
v3="$(scn_provider_verdict "$v3" "$prov")" || exit 1
src="$(scn_source "$s3")" || exit 1
why="$(scn_why "both copies had more than $THR queued prompts, so avoid-busy-replicas dropped both, and restricted-stays-local drops the provider stand-in for burst-restricted; nothing was left and onEmpty is Reject, so the request fails closed" "${pre[@]}")" || exit 1
scn_step "$v3" 3 "refused (HTTP 403) by rule $RULE, nothing sent to the provider stand-in" "$s3" "$why" "$src"
decision_line "$d0" "$d1"
scn_required "provider-burst step 3: every copy busy, a burst-restricted request is refused naming the rule and the provider stand-in receives nothing" "$v3"

# The copies still work through what they queued; the next scenario's idle
# wait covers that.
release_busy copy-a
release_busy copy-b

rc=0
scn_summary || rc=$?
exit "$rc"
