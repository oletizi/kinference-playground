#!/usr/bin/env bash
# size: size-based substitution. With the size policy attached, a cheap-app
# request that is small on both counts (a prompt under 100 input tokens and
# max_tokens under 50) is served by the small model, sim-model-small
# (small-a, this demo's addition); any other cheap-app request keeps the
# model it asked for, sim-model, on a standard copy (copy-a or copy-b).
# Every request asks for sim-model. Run it with: just demo cheaper-model run size
#
#   1. "size check one", max_tokens 3: small-a.
#   2. A 110-word prompt, max_tokens 3: a standard copy (input over).
#   3. "size check three", max_tokens 200: a standard copy (output over).
#   4. "size check four", max_tokens 49: small-a (just under the bound).
#   5. "size check five", max_tokens 50: a standard copy (at the bound).
#   6. An 80-word prompt, max_tokens 3: small-a (input under).
#
# Every step is a required check. max_tokens is set by the client, so it is
# tested at its exact bound (49 and 50). The scenario does not read the
# input-token count the policy matched on, so the input bound is tested with
# clear margins (prompts the simulator counted as about 85 and 115 tokens in a
# recorded run on these pins), never at 99 and 100. Before each request
# every simulator must be idle on a fresh, settled read (wait_idle), and
# right after it they are read again (idle_still) and their pods compared
# with the pods read before; any change around the request makes the step
# inconclusive. Where a request went comes only from its own response
# (lib/scenario.sh's attribution). The rule-match counter is shown next to
# each step, never scored; what the response's model field names for a
# request small-a served is a capability finding, never scored.
#
# Request size is the chosen heuristic: it is not evidence that a prompt is
# simple, or that the small model suits it. "Less expensive" is an
# illustrative assumption.
#
# Usage: size.sh <kube-context>

source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/prelude.sh"
trap scn_cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

TENANT=cheap-app
SMALL="small-requests matched and considers only $SCN_SMALL_MODEL"
STANDARD="small-requests did not match and standard keeps the model the request asked for"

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
  scn_finding "cheaper-model size step $1: the response's model field, for a request for $MODEL_NAME served by small-a" "$disp"
}

# size_step <n> <prompt-file> <max_tokens> <small|standard> <check> <explanation>:
# one request between fresh settled reads of every simulator, its verdict,
# the rule-match counter's movement and the model-field finding.
size_step() {
  local n="$1" file="$SCN_PROMPTS/$2" mt="$3" want="$4" check="$5" text="$6"
  local m0 m1 mem=changed ab bb sb aa ba sa p0 p1 expect label v why d
  m0="$(sims_membership copy-a copy-b small-a)" || exit 1
  ab="$(wait_idle copy-a "$SCN_IDLE_TIMEOUT" "$MODEL_NAME")" || exit 1
  bb="$(wait_idle copy-b "$SCN_IDLE_TIMEOUT" "$MODEL_NAME")" || exit 1
  sb="$(wait_idle small-a "$SCN_IDLE_TIMEOUT" "$SCN_SMALL_MODEL")" || exit 1
  p0="$(scn_metrics_page)" || exit 1
  RESULT="$(SCN_SEND_MAX_TOKENS="$mt" send "size-$n" "$TENANT" "$file")" || exit 1
  p1="$(scn_metrics_page)" || exit 1
  aa="$(idle_still copy-a "$MODEL_NAME")" || exit 1
  ba="$(idle_still copy-b "$MODEL_NAME")" || exit 1
  sa="$(idle_still small-a "$SCN_SMALL_MODEL")" || exit 1
  m1="$(sims_membership copy-a copy-b small-a)" || exit 1
  if [ "$m0" = "$m1" ]; then mem=settled; fi
  PRE=("copy-a idle before=$ab" "copy-b idle before=$bb" "small-a idle before=$sb"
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
  model_finding "$n"
  scn_required "cheaper-model size step $n: $check" "$v"
}

scn_header_policy size "$SCN_CTX" "cheaper-model size policy" "$SCN_CHEAP_SIZE_NAME" "$SCN_CHEAP_SIZE_SPEC_SHA256" \
  cheaper-model policies/cheaper-model-size.yaml
scn_require_additions .
gw_open "$SCN_CTX"

echo "-- step 1: a short prompt, max_tokens 3"
size_step 1 size-short-in.txt 3 small "a short prompt with max_tokens 3 is served by small-a ($SCN_SMALL_MODEL)" \
  "the prompt is under 100 input tokens and max_tokens 3 is under 50, so $SMALL"

echo "-- step 2: a 110-word prompt, max_tokens 3"
size_step 2 size-long-input.txt 3 standard "a 110-word prompt with max_tokens 3 keeps $MODEL_NAME" \
  "the prompt is well over 100 input tokens, so $STANDARD"

echo "-- step 3: a short prompt, max_tokens 200"
size_step 3 size-long-output.txt 200 standard "a short prompt with max_tokens 200 keeps $MODEL_NAME" \
  "max_tokens 200 is not under 50, so $STANDARD"

echo "-- step 4: a short prompt, max_tokens 49"
size_step 4 size-max-below.txt 49 small "max_tokens 49, under the bound of 50, is served by small-a" \
  "the prompt is under 100 input tokens and max_tokens 49 is under 50, so $SMALL"

echo "-- step 5: a short prompt, max_tokens 50"
size_step 5 size-max-at.txt 50 standard "max_tokens 50, at the bound, keeps $MODEL_NAME" \
  "max_tokens 50 is not under 50 (the bound is lessThan), so $STANDARD"

echo "-- step 6: an 80-word prompt, max_tokens 3"
size_step 6 size-input-under.txt 3 small "an 80-word prompt with max_tokens 3 is served by small-a" \
  "the prompt is well under 100 input tokens and max_tokens 3 is under 50, so $SMALL"

rc=0
scn_summary || rc=$?
exit "$rc"
