#!/usr/bin/env bash
# simple-prompts: Buoyant's "send the simple prompts to less expensive
# models", with the cheaper-model policy attached. A request from tenant
# cheap-app asking for sim-model matches rule simple-consider-cheaper, which
# considers sim-model-small (small-a, this demo's addition) and sim-model
# (copy-a and copy-b) and selects the copy with the lowest predicted time to
# first token; small-a's routing profile, smaller-model, predicts lower, so
# small-a serves it. A request from another tenant matches no rule and keeps
# sim-model on a standard copy. Every request asks for sim-model. Run it with:
# just demo cheaper-model run simple-prompts
#
#   1. A short cheap-app prompt: small-a.
#   2. A five-turn cheap-app conversation (300 words): small-a.
#   3. The same kind of conversation from tenant research: a standard copy.
#
# Every step is a required check. Every prompt is unique to its step, and
# before the first request every simulator's cache is cleared
# (reset_caches), so no copy holds a step's prompt. Before each request every
# simulator must be idle on a fresh, settled read (wait_idle), and right
# after it they are read again (idle_still) and their pods compared with the
# pods read before; a cache reset that is not verified, or any change around
# the request, makes the step inconclusive. Where a request went comes only
# from its own response (lib/scenario.sh's attribution). Shown next to each
# step and never scored: the rule-match counter, and each candidate's
# predicted time to first token from Kinference's
# kinference_predicted_ttft_ms. What the response's model field names for a
# request small-a served is a capability finding, never scored.
#
# The tenant match stands in for identifying a simple prompt. "Cheaper" and
# "less expensive" are illustrative labels; the profiles' numbers are
# configured, simulated values.
#
# Usage: simple-prompts.sh <kube-context>

source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/prelude.sh"
trap scn_cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

CHEAP="tenant cheap-app asked for $MODEL_NAME, so simple-consider-cheaper matched: it considers $SCN_SMALL_MODEL and $MODEL_NAME and selects the copy with the lowest predicted time to first token, and small-a's routing profile (smaller-model) predicts lower"
OTHER="tenant research matches no rule, so the request is served locally with the model it asked for (unmatched: ServeLocal)"

# model_finding <n>: what step <n>'s response model field names, when small-a served it.
model_finding() {
  local dest names disp
  dest="$(jq -er '.destination' <<<"$RESULT")" || die "step $1: the send result has no destination"
  [ "$dest" = small-a ] || return 0
  names="$(jq -r '.models | join(", ")' <<<"$RESULT")" || die "step $1: the send result has no models"
  if [ -z "$names" ]; then disp="not shown: the response carried no model field"
  elif [ "$names" = "$SCN_SMALL_MODEL" ]; then disp="names $SCN_SMALL_MODEL, the model small-a serves, not $MODEL_NAME"
  else disp="names $names"; fi
  echo "  response model field: $disp (a capability finding: reported, never scored)"
  scn_finding "cheaper-model simple-prompts step $1: the response's model field, for a request for $MODEL_NAME served by small-a" "$disp"
}

# simple_step <n> <tenant> <prompt-file> <small|standard> <check> <explanation>:
# one request between fresh settled reads of every simulator, its verdict,
# the rule-match counter's movement, each candidate's prediction and the
# model-field finding.
simple_step() {
  local n="$1" tenant="$2" file="$SCN_PROMPTS/$3" want="$4" check="$5" text="$6"
  local m0 m1 mem=changed ab bb sb aa ba sa p0 p1 expect label v why d pr
  m0="$(sims_membership copy-a copy-b small-a)" || exit 1
  ab="$(wait_idle copy-a "$SCN_IDLE_TIMEOUT" "$MODEL_NAME")" || exit 1
  bb="$(wait_idle copy-b "$SCN_IDLE_TIMEOUT" "$MODEL_NAME")" || exit 1
  sb="$(wait_idle small-a "$SCN_IDLE_TIMEOUT" "$SCN_SMALL_MODEL")" || exit 1
  p0="$(scn_metrics_page)" || exit 1
  RESULT="$(send "simple-$n" "$tenant" "$file")" || exit 1
  p1="$(scn_metrics_page)" || exit 1
  aa="$(idle_still copy-a "$MODEL_NAME")" || exit 1
  ba="$(idle_still copy-b "$MODEL_NAME")" || exit 1
  sa="$(idle_still small-a "$SCN_SMALL_MODEL")" || exit 1
  m1="$(sims_membership copy-a copy-b small-a)" || exit 1
  if [ "$m0" = "$m1" ]; then mem=settled; fi
  PRE=("caches reset=$RESET" "copy-a idle before=$ab" "copy-b idle before=$bb" "small-a idle before=$sb"
    "copy-a idle after=$aa" "copy-b idle after=$ba" "small-a idle after=$sa" "pods unchanged=$mem")
  scn_pre_line "${PRE[@]}"
  if [ "$want" = small ]; then
    expect=served:small-a; label="small-a ($SCN_SMALL_MODEL)"
  else
    expect=local; label="a standard copy (copy-a or copy-b, $MODEL_NAME)"
  fi
  v="$(scn_verdict "$expect" "$RESULT" "${PRE[@]}")" || exit 1
  why="$(scn_why "$text" "${PRE[@]}")" || exit 1
  scn_step "$v" "$n" "$label" "$RESULT" "$why" policy-reading
  d="$(scn_decision_delta "$(scn_page_lines kinference_policy_rule_matches_total "$p0")" \
    "$(scn_page_lines kinference_policy_rule_matches_total "$p1")")" || exit 1
  echo "  rule matches (kinference_policy_rule_matches_total): $d (a counter over all of Kinference's traffic; shown, not scored)"
  pr="$(scn_predictions_line "$p0" "$p1" "copy-a=$IP_COPY_A" "copy-b=$IP_COPY_B" "small-a=$IP_SMALL_A")" || exit 1
  echo "  predicted time to first token (kinference_predicted_ttft_ms; shown, not scored): $pr"
  model_finding "$n"
  scn_required "cheaper-model simple-prompts step $n: $check" "$v"
}

scn_header_policy simple-prompts "$SCN_CTX" "cheaper-model policy" "$SCN_CHEAP_NAME" "$SCN_CHEAP_SPEC_SHA256" \
  cheaper-model policies/cheaper-model.yaml
scn_require_additions .
gw_open "$SCN_CTX"
IP_COPY_A="$(_scn_copy_ip copy-a)" || exit 1
IP_COPY_B="$(_scn_copy_ip copy-b)" || exit 1
IP_SMALL_A="$(_scn_copy_ip small-a)" || exit 1

echo "-- before the first step: clear every simulator's cache"
RESET="$(reset_caches)" || exit 1

echo "-- step 1: a short cheap-app prompt"
simple_step 1 cheap-app simple-short.txt small \
  "a short cheap-app request for $MODEL_NAME is served by small-a ($SCN_SMALL_MODEL)" "$CHEAP"

echo "-- step 2: a five-turn cheap-app conversation"
simple_step 2 cheap-app simple-conversation.messages.json small \
  "a multi-turn cheap-app conversation for $MODEL_NAME is served by small-a ($SCN_SMALL_MODEL)" "$CHEAP"

echo "-- step 3: the same kind of conversation from tenant research"
simple_step 3 research other-tenant-conversation.messages.json standard \
  "the same kind of conversation from tenant research keeps $MODEL_NAME on a standard copy" "$OTHER"

rc=0
scn_summary || rc=$?
exit "$rc"
