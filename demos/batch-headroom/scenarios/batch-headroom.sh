#!/usr/bin/env bash
# batch-headroom: batch work runs only on a local copy with room to spare and
# is refused when no copy has room, while interactive work is still served
# locally. Batch work is marked by tenant (batch-jobs), never by qos.
# Run it with: just demo batch-headroom run batch-headroom
#
#   1. copy-a over the limit (more than 2 queued prompts), copy-b with room:
#      a batch-jobs request is served by copy-b.
#   2. Both copies over the limit: a batch-jobs request is refused (HTTP 403)
#      naming the rule, and neither copy receives it.
#   3. Both copies still over the limit: a batch-interactive request is
#      served by a local copy.
#
# Every step is a required check. A copy is kept over the limit by a
# replenishing hold (hold_busy ... replenish): SCN_HOLD_LOOPS client loops,
# each re-sending a short request straight to the copy's Service as the last
# completes, so the queue stays full and a request queued behind it still
# completes. Over the limit means observed: Kinference's queue signal
# settles right before the request and is still there after it
# (wait_queue_settled, queue_still); any change around the request makes the
# step inconclusive. Where a request went comes only from its own response
# (lib/scenario.sh's attribution). "Neither copy receives it" is Kinference's
# refusal plus each copy's log bracketed by a marker sent straight to that
# copy before the request and one after (sim_mark, sim_bracket): the batch
# rule considers local copies only, so the two copies are every place the
# request could have gone. Step 3's 2xx shows only that interactive work was
# served locally while every copy was over the batch limit: not a latency
# guarantee, QoS scheduling, or protection of interactive performance. Each
# step also shows how Kinference's decision-outcome counter moved; that
# counter covers all traffic, so it is shown, not scored.
#
# Usage: batch-headroom.sh <kube-context>

source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/prelude.sh"
trap scn_cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

PROBE="$SCN_PROMPTS/probe.txt"
THR="$SCN_QUEUE_THRESHOLD"
RULE="$SCN_BATCH_RULE"

# decision_line <before> <after>: the decision-outcome counter's movement.
decision_line() {
  local d
  d="$(scn_decision_delta "$1" "$2")" || exit 1
  printf "  decision outcome (kinference_policy_decisions_total): %s (a counter over all of Kinference's traffic, not a receipt for this request; shown, not scored)\n" "$d"
}

scn_header_policy batch-headroom "$SCN_CTX" "batch-headroom policy" "$SCN_BATCH_NAME" "$SCN_BATCH_SPEC_SHA256" \
  batch-headroom policies/batch-headroom.yaml
gw_open "$SCN_CTX"
ia="$(wait_idle copy-a "$SCN_IDLE_TIMEOUT")" || exit 1
ib="$(wait_idle copy-b "$SCN_IDLE_TIMEOUT")" || exit 1
echo "-- start: both copies idle (copy-a idle=$ia, copy-b idle=$ib)"

echo "-- step 1: copy-a over the limit, copy-b with room to spare"
hold_busy copy-a "$SCN_HOLD_LOOPS" replenish
d0="$(decision_outcomes)" || exit 1
a_pre="$(wait_queue_settled copy-a above "$THR" "$SCN_BUSY_SETTLE_TIMEOUT")" || exit 1
b_pre="$(wait_queue_settled copy-b below "$THR" "$SCN_BELOW_SETTLE_TIMEOUT")" || exit 1
s1="$(send step-1 batch-jobs "$PROBE")" || exit 1
a_post="$(queue_still copy-a above "$THR")" || exit 1
b_post="$(queue_still copy-b below "$THR")" || exit 1
d1="$(decision_outcomes)" || exit 1
pre=("copy-a idle at start=$ia" "copy-b idle at start=$ib"
  "copy-a above $THR before=$a_pre" "copy-b below $THR before=$b_pre"
  "copy-a above $THR after=$a_post" "copy-b below $THR after=$b_post")
scn_pre_line "${pre[@]}"
v1="$(scn_verdict copy-b "$s1" "${pre[@]}")" || exit 1
why="$(scn_why "copy-a had more than $THR queued prompts, so no-headroom dropped it; copy-b had room to spare and was the only candidate left" "${pre[@]}")" || exit 1
scn_step "$v1" 1 "copy-b, the copy with room to spare" "$s1" "$why" policy-reading
decision_line "$d0" "$d1"
scn_required "batch-headroom step 1: copy-a over the limit, a batch-jobs request is served by copy-b, the copy with room to spare" "$v1"

echo "-- step 2: both copies over the limit, a batch-jobs request"
hold_busy copy-b "$SCN_HOLD_LOOPS" replenish
d0="$(decision_outcomes)" || exit 1
since="$(date -u +%Y-%m-%dT%H:%M:%SZ)" || die "cannot read the time"
ma_before="$(provider_marker_id before-step-2-copy-a)" || exit 1
ma_after="$(provider_marker_id after-step-2-copy-a)" || exit 1
mb_before="$(provider_marker_id before-step-2-copy-b)" || exit 1
mb_after="$(provider_marker_id after-step-2-copy-b)" || exit 1
# A marker that fails to send is missing from the log, and sim_bracket then
# reports uncovered: the step cannot pass without all four. Each marker
# waits in the copy's queue behind the hold, so they are sent before the
# settle, and the after markers once the after-reads are taken.
sim_mark copy-a "$ma_before" || true
sim_mark copy-b "$mb_before" || true
a_pre="$(wait_queue_settled copy-a above "$THR" "$SCN_BUSY_SETTLE_TIMEOUT")" || exit 1
b_pre="$(wait_queue_settled copy-b above "$THR" "$SCN_BUSY_SETTLE_TIMEOUT")" || exit 1
s2="$(send step-2 batch-jobs "$PROBE")" || exit 1
a_post="$(queue_still copy-a above "$THR")" || exit 1
b_post="$(queue_still copy-b above "$THR")" || exit 1
d1="$(decision_outcomes)" || exit 1
sim_mark copy-a "$ma_after" || true
sim_mark copy-b "$mb_after" || true
rid2="$(jq -er '.request_id' <<<"$s2")" || die "step 2: the send result has no request id"
la="$(sim_bracket copy-a "$rid2" "$ma_before" "$ma_after" "$since")" || exit 1
lb="$(sim_bracket copy-b "$rid2" "$mb_before" "$mb_after" "$since")" || exit 1
pre=("copy-a above $THR before=$a_pre" "copy-b above $THR before=$b_pre"
  "copy-a above $THR after=$a_post" "copy-b above $THR after=$b_post")
scn_pre_line "${pre[@]}"
echo "  copy-a log for $rid2, between markers $ma_before and $ma_after: $la"
echo "  copy-b log for $rid2, between markers $mb_before and $mb_after: $lb"
echo "  (absent: the copy received nothing; uncovered: its log does not hold both markers in order, so it cannot show that)"
v2="$(scn_verdict "refused:$RULE" "$s2" "${pre[@]}")" || exit 1
v2="$(scn_provider_verdict "$v2" "$la")" || exit 1
v2="$(scn_provider_verdict "$v2" "$lb")" || exit 1
src="$(scn_source "$s2")" || exit 1
why="$(scn_why "both copies had more than $THR queued prompts, so no-headroom dropped both; the batch rule considers local copies only, so nothing was left and onEmpty is Reject" "${pre[@]}")" || exit 1
scn_step "$v2" 2 "refused (HTTP 403) by rule $RULE, nothing sent to either copy" "$s2" "$why" "$src"
decision_line "$d0" "$d1"
scn_required "batch-headroom step 2: every copy over the limit, a batch-jobs request is refused naming the rule and neither copy receives it" "$v2"

echo "-- step 3: both copies still over the limit, a batch-interactive request"
d0="$(decision_outcomes)" || exit 1
a_pre="$(wait_queue_settled copy-a above "$THR" "$SCN_BUSY_SETTLE_TIMEOUT")" || exit 1
b_pre="$(wait_queue_settled copy-b above "$THR" "$SCN_BUSY_SETTLE_TIMEOUT")" || exit 1
s3="$(send step-3 batch-interactive "$PROBE")" || exit 1
a_post="$(queue_still copy-a above "$THR")" || exit 1
b_post="$(queue_still copy-b above "$THR")" || exit 1
d1="$(decision_outcomes)" || exit 1
pre=("copy-a above $THR before=$a_pre" "copy-b above $THR before=$b_pre"
  "copy-a above $THR after=$a_post" "copy-b above $THR after=$b_post")
scn_pre_line "${pre[@]}"
v3="$(scn_verdict local "$s3" "${pre[@]}")" || exit 1
why="$(scn_why "the interactive rule excludes nothing, so both copies stayed candidates although both had more than $THR queued prompts, and select took the one with the lower predicted time to first token" "${pre[@]}")" || exit 1
scn_step "$v3" 3 "a local copy (copy-a or copy-b)" "$s3" "$why" policy-reading
echo "  This shows only that interactive work was served locally while every copy was over the batch limit: not a latency guarantee, QoS scheduling, or protection of interactive performance."
decision_line "$d0" "$d1"
scn_required "batch-headroom step 3: every copy over the limit, a batch-interactive request is served by a local copy" "$v3"

# The copies still work through what they queued; the next scenario's idle
# wait covers that.
release_busy copy-a
release_busy copy-b

rc=0
scn_summary || rc=$?
exit "$rc"
