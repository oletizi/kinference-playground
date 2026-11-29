#!/usr/bin/env bash
# budget: a latency budget. With the budget policy attached, every cheap-app
# request considers the local copies of both models, the standard sim-model
# (copy-a, copy-b) and the small sim-model-small (small-a, this demo's
# addition); a candidate whose predicted time to first token is over 404 ms
# is dropped, the lowest prediction left is served, and the request is
# refused when nothing is left (onEmpty: Reject). Every request asks for
# sim-model. Run it with: just demo cheaper-model run budget
#
#   1. copy-a and copy-b held busy, small-a idle: small-a, the only
#      candidate within budget, serves the request.
#   2. small-a held as well: every candidate is over budget, the request is
#      refused (HTTP 403) naming the rule, and no worker receives it.
#   3. copy-b released and idle again, copy-a and small-a still held:
#      copy-b, the only candidate within budget, serves the request.
#
# These are the three single-survivor decisions of a recorded run on these
# pins, in its order and with its prompts ("budget check <step>"). No step
# has two candidates within budget: with every worker idle, small-a would
# win only because its prediction leaves out the prompt (the README's
# tokenize finding; an inference from the recorded idle values, since no
# such decision was sent), so no such step is run.
#
# Every step is a required check: its destination (from its own response,
# lib/scenario.sh's attribution), the budget invariant over every candidate
# the rule considered (scn_invariant_verdict, lib/scenario_budget.sh), and
# the step's setup (the predictions put exactly the intended candidate, or
# none, within budget). Each candidate's prediction is its
# kinference_predicted_ttft_ms _sum change between Kinference metrics read
# right before and right after the request, and only over a window that held
# this one decision (scn_candidate_predictions); otherwise the step reports
# its destination and Kinference's own emitted prediction, and is
# inconclusive. A worker is held busy by a replenishing hold (hold_busy ...
# replenish) straight to its Service, not through the gateway, so the holds
# make no picks; busy means Kinference's queue reading settled above 2 right
# before the request and still there after it, idle means wait_idle's
# nothing at all. Any change around the request makes the step
# inconclusive. "No worker receives it" in step 2 is Kinference's refusal
# plus each worker's log bracketed by a marker sent straight to it before
# the request and one after (sim_mark, sim_bracket): the rule considers
# these three local workers only. Which model served is a capability
# finding, never scored. The budget is a configured bound on simulated
# predictions: a functional test, not a benchmark.
#
# Usage: budget.sh <kube-context>

source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/prelude.sh"
trap scn_cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

TENANT=cheap-app
THR="$SCN_QUEUE_THRESHOLD"
BUDGET="$SCN_CHEAP_BUDGET_MS"
TIE="$SCN_CHEAP_TIE_MS"
RULE="$SCN_CHEAP_BUDGET_RULE"
WORKERS=(copy-a copy-b small-a)

# model_of <worker>: the model the worker serves.
model_of() { if [ "$1" = small-a ]; then echo "$SCN_SMALL_MODEL"; else echo "$MODEL_NAME"; fi; }

# begin: the step's start: pod membership, the time and each worker's pod IP.
begin() {
  M0="$(sims_membership "${WORKERS[@]}")" || exit 1
  SINCE="$(date -u +%Y-%m-%dT%H:%M:%SZ)" || die "cannot read the time"
  IP_A="$(_scn_copy_ip copy-a)" || exit 1
  IP_B="$(_scn_copy_ip copy-b)" || exit 1
  IP_S="$(_scn_copy_ip small-a)" || exit 1
}

# before <worker> <busy|idle> / after <worker> <busy|idle>: the worker's
# state right before the request (a fresh settled read) and right after it.
before() {
  if [ "$2" = busy ]; then wait_queue_settled "$1" above "$THR" "$SCN_BUSY_SETTLE_TIMEOUT" "$(model_of "$1")"
  else wait_idle "$1" "$SCN_IDLE_TIMEOUT" "$(model_of "$1")"; fi
}
after() {
  if [ "$2" = busy ]; then queue_still "$1" above "$THR" "$(model_of "$1")"
  else idle_still "$1" "$(model_of "$1")"; fi
}
label() { if [ "$1" = busy ]; then echo "above $THR"; else echo idle; fi; }

# decide <n> <state-a> <state-b> <state-s>: the settled reads, the request
# between two Kinference metrics snapshots (P0, P1), the reads after and the
# pods; sets RESULT and PRE.
decide() {
  local n="$1" sa="$2" sb="$3" ss="$4" ab bb sbb aa ba saa m1 mem=changed
  ab="$(before copy-a "$sa")" || exit 1
  bb="$(before copy-b "$sb")" || exit 1
  sbb="$(before small-a "$ss")" || exit 1
  P0="$(scn_metrics_page)" || exit 1
  RESULT="$(send "budget-$n" "$TENANT" "$SCN_PROMPTS/budget-$n.txt")" || exit 1
  P1="$(scn_metrics_page)" || exit 1
  aa="$(after copy-a "$sa")" || exit 1
  ba="$(after copy-b "$sb")" || exit 1
  saa="$(after small-a "$ss")" || exit 1
  m1="$(sims_membership "${WORKERS[@]}")" || exit 1
  if [ "$M0" = "$m1" ]; then mem=settled; fi
  PRE=("copy-a $(label "$sa") before=$ab" "copy-b $(label "$sb") before=$bb" "small-a $(label "$ss") before=$sbb"
    "copy-a $(label "$sa") after=$aa" "copy-b $(label "$sb") after=$ba" "small-a $(label "$ss") after=$saa"
    "pods unchanged=$mem")
  scn_pre_line "${PRE[@]}"
}

# judge <want: worker|none>: the per-candidate predictions, the invariant,
# the setup and Kinference's observation event; sets INV and SETUP.
judge() {
  local want="$1" rid obs preds dest status rule outcome line c txt="" cands=()
  rid="$(jq -er '.request_id' <<<"$RESULT")" || die "the send result has no request id"
  dest="$(jq -er '.destination' <<<"$RESULT")" || die "the send result has no destination"
  status="$(jq -er '.status' <<<"$RESULT")" || die "the send result has no status"
  rule="$(jq -r '.rule // ""' <<<"$RESULT")" || die "cannot read the send result's rule"
  obs="$(scn_observed_prediction "$rid" "$SINCE")" || exit 1
  preds="$(scn_candidate_predictions "$P0" "$P1" "copy-a=$IP_A" "copy-b=$IP_B" "small-a=$IP_S")" || exit 1
  case "$preds" in
    "not isolated: "*)
      echo "  per-candidate predictions: not shown (the window is $preds); destination $dest; Kinference's observation event for $rid: $obs"
      echo "  invariant: not checked: no per-candidate predictions for this decision"
      INV=inconclusive; SETUP=unknown
      return 0 ;;
  esac
  while read -r c; do cands+=("$c"); txt+="${txt:+, }${c%%=*} ${c#*=} ms"; done <<<"$preds"
  echo "  predicted time to first token per candidate (kinference_predicted_ttft_ms, its _sum change over a window holding only this decision; simulated): $txt (budget $BUDGET ms)"
  case "$status:$dest" in
    200:copy-a|200:copy-b|200:small-a) outcome="chosen=$dest" ;;
    403:none) if [ -n "$rule" ]; then outcome=refused; else outcome="HTTP-403-naming-no-rule"; fi ;;
    *) outcome="destination-$dest-HTTP-$status" ;;
  esac
  line="$(scn_invariant_verdict "$outcome" "$BUDGET" "$TIE" "${cands[@]}")" || exit 1
  echo "  invariant (budget $BUDGET ms, tie tolerance $TIE ms): $line"
  INV="${line%%:*}"
  SETUP="$(scn_budget_setup "$want" "$BUDGET" "${cands[@]}")" || exit 1
  if [ "$want" = none ]; then c="every candidate over the $BUDGET ms budget"; else c="$want alone within the $BUDGET ms budget"; fi
  if [ "$SETUP" = met ]; then echo "  setup: met: $c"; else echo "  setup: not met: this step needs $c"; fi
  echo "  Kinference's observation event for $rid: $obs (shown, not scored)"
}

# report <n> <expect> <expect-label> <explanation> <check> [log-state]...: the
# step's verdict, line, decision counter, finding and required check.
report() {
  local n="$1" expect="$2" elabel="$3" text="$4" check="$5" pre dv v why src d dest s
  shift 5
  pre="$(scn_preconds "${PRE[@]}")" || exit 1
  dv="$(scn_verdict "$expect" "$RESULT" "${PRE[@]}")" || exit 1
  for s in "$@"; do dv="$(scn_provider_verdict "$dv" "$s")" || exit 1; done
  v="$(scn_budget_verdict "$pre" "$dv" "$INV" "$SETUP")" || exit 1
  if [ "$SETUP" = unmet ]; then
    why="the predictions did not put the candidates where this step needs them (see the setup line), so it did not test what it meant to"
  else
    why="$(scn_why "$text" "${PRE[@]}")" || exit 1
  fi
  src="$(scn_source "$RESULT")" || exit 1
  scn_step "$v" "$n" "$elabel" "$RESULT" "$why" "$src"
  d="$(scn_decision_delta "$(scn_page_lines kinference_policy_decisions_total "$P0")" \
    "$(scn_page_lines kinference_policy_decisions_total "$P1")")" || exit 1
  echo "  decision outcome (kinference_policy_decisions_total): $d (a counter over all of Kinference's traffic, not a receipt for this request; shown, not scored)"
  dest="$(jq -r 'if .status == 200 then .destination else "" end' <<<"$RESULT")" || die "cannot read the send result"
  case "$dest" in
    small-a) scn_finding "cheaper-model budget step $n: which model served" "the small model, $SCN_SMALL_MODEL (small-a)" ;;
    copy-a|copy-b) scn_finding "cheaper-model budget step $n: which model served" "the standard model, $MODEL_NAME ($dest)" ;;
    "") ;;
    *) scn_finding "cheaper-model budget step $n: which model served" "neither (destination $dest)" ;;
  esac
  scn_required "cheaper-model budget step $n: $check" "$v"
}

scn_header_policy budget "$SCN_CTX" "cheaper-model budget policy" "$SCN_CHEAP_BUDGET_NAME" "$SCN_CHEAP_BUDGET_SPEC_SHA256" \
  cheaper-model policies/cheaper-model-budget.yaml
scn_require_additions .
scn_require_kinference_deployment "$SCN_CTX"
gw_open "$SCN_CTX"
ia="$(wait_idle copy-a "$SCN_IDLE_TIMEOUT" "$MODEL_NAME")" || exit 1
ib="$(wait_idle copy-b "$SCN_IDLE_TIMEOUT" "$MODEL_NAME")" || exit 1
is="$(wait_idle small-a "$SCN_IDLE_TIMEOUT" "$SCN_SMALL_MODEL")" || exit 1
echo "-- start: every worker idle (copy-a idle=$ia, copy-b idle=$ib, small-a idle=$is)"

echo "-- step 1: copy-a and copy-b busy, small-a idle"
hold_busy copy-a "$SCN_HOLD_LOOPS" replenish
hold_busy copy-b "$SCN_HOLD_LOOPS" replenish
begin
decide 1 busy busy idle
judge small-a
report 1 served:small-a "small-a, the only candidate within the $BUDGET ms budget" \
  "copy-a and copy-b were predicted over the $BUDGET ms budget, so over-budget dropped them, and small-a was the only candidate left" \
  "both standard copies busy, small-a idle: small-a, the only candidate within budget, serves the request"

echo "-- step 2: every worker busy"
hold_busy small-a "$SCN_HOLD_LOOPS" replenish "$SCN_SMALL_MODEL"
begin
# A marker that fails to send is missing from the log, and sim_bracket then
# reports uncovered: the step cannot pass without all six. Each marker waits
# in the worker's queue behind the hold, so the before markers go before the
# settle, and the after markers once the after-reads are taken.
MK_BEFORE=(); MK_AFTER=()
for w in "${WORKERS[@]}"; do
  m="$(provider_marker_id "before-budget-2-$w")" || exit 1
  MK_BEFORE+=("$m")
  m="$(provider_marker_id "after-budget-2-$w")" || exit 1
  MK_AFTER+=("$m")
done
for i in 0 1 2; do sim_mark "${WORKERS[$i]}" "${MK_BEFORE[$i]}" "$(model_of "${WORKERS[$i]}")" || true; done
decide 2 busy busy busy
for i in 0 1 2; do sim_mark "${WORKERS[$i]}" "${MK_AFTER[$i]}" "$(model_of "${WORKERS[$i]}")" || true; done
rid2="$(jq -er '.request_id' <<<"$RESULT")" || die "step 2: the send result has no request id"
LOGS=()
for i in 0 1 2; do
  m="$(sim_bracket "${WORKERS[$i]}" "$rid2" "${MK_BEFORE[$i]}" "${MK_AFTER[$i]}" "$SINCE")" || exit 1
  LOGS+=("$m")
  echo "  ${WORKERS[$i]} log for $rid2, between markers ${MK_BEFORE[$i]} and ${MK_AFTER[$i]}: ${LOGS[$i]}"
done
echo "  (absent: the worker received nothing; uncovered: its log does not hold both markers in order, so it cannot show that)"
judge none
report 2 "refused:$RULE" "refused (HTTP 403) by rule $RULE, sent to no worker" \
  "every candidate was predicted over the $BUDGET ms budget, so over-budget dropped them all, and onEmpty is Reject" \
  "every candidate busy and over budget: the request is refused naming the rule, and no worker receives it" "${LOGS[@]}"

echo "-- step 3: copy-b released and idle again, copy-a and small-a busy"
release_busy copy-b
begin
decide 3 busy idle busy
judge copy-b
report 3 copy-b "copy-b, the only candidate within the $BUDGET ms budget" \
  "copy-a and small-a were predicted over the $BUDGET ms budget, so over-budget dropped them, and copy-b was the only candidate left" \
  "copy-b idle again, copy-a and small-a busy: copy-b, the only candidate within budget, serves the request"
echo "  Only single-survivor decisions are shown: the drop and the refusal are checked, choosing between two candidates within budget is not. The rule selects by predicted speed, not by cost."

# The workers still work through what they queued; the next scenario's idle
# wait covers that.
release_busy copy-a
release_busy small-a

rc=0
scn_summary || rc=$?
exit "$rc"
