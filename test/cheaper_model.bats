load cheaper_model_helpers

# The cheaper-model demo (demos/cheaper-model): its size and budget
# scenarios run against the stubs, the budget invariant, and its README.
# Every assertion stands on its own line and uses a failing helper (see
# test/helpers.bash). The library's pure pieces are in cheaper_model_lib.bats.

# inv <args>: scn_invariant_verdict with lib/scenario_budget.sh loaded.
inv() {
  run bash -c "source '$REPO_ROOT/lib/common.sh'; source '$REPO_ROOT/lib/scenario_budget.sh'; scn_invariant_verdict $*"
}

# ---- size

@test "small request served by small-a is pass" {
  demo
  size_cluster
  run_script "$SIZE_SCRIPT"
  assert_output_has "preconditions: copy-a idle before=settled, copy-b idle before=settled, small-a idle before=settled, copy-a idle after=settled, copy-b idle after=settled, small-a idle after=settled, pods unchanged=settled" || return 1
  assert_output_has "[pass] step 1: expected small-a (sim-model-small); got small-a (HTTP 200); per the policy: the prompt is under 100 input tokens and max_tokens 3 is under 50, so small-requests matched and considers only sim-model-small" || return 1
  assert_output_has "$SIZE1: pass" || return 1
  assert_log "curl POST http://$GW rid=$RID-size-1 tenant=cheap-app " || return 1
  assert_eq '{"model":"sim-model","content":"size check one","max_tokens":3}' \
    "$(gw_data 1 | jq -c '{model, content: .messages[0].content, max_tokens}')" || return 1
  assert_output_has 'rule matches (kinference_policy_rule_matches_total): {rule="small-requests"} +1 (a counter over all of Kinference'"'"'s traffic; shown, not scored)' || return 1
  assert_output_has "capability finding: cheaper-model size step 1: the response's model field, for a request for sim-model served by small-a: names sim-model-small, the model small-a serves, not sim-model" || return 1
  assert_all_dead
}

@test "small request served by a standard copy is fail" {
  demo
  size_cluster
  gw_served 1 "$POD_A" sim-model
  run_script "$SIZE_SCRIPT"
  assert_status 1 || return 1
  assert_output_has "[fail] step 1: expected small-a (sim-model-small); got copy-a (HTTP 200); the policy intended: " || return 1
  assert_output_has "$SIZE1: fail" || return 1
}

@test "long input keeps sim-model is pass" {
  demo
  size_cluster
  run_script "$SIZE_SCRIPT"
  assert_output_has "[pass] step 2: expected a standard copy (copy-a or copy-b, sim-model); got copy-a (HTTP 200); per the policy: the prompt is well over 100 input tokens, so small-requests did not match and standard keeps the model the request asked for" || return 1
  assert_output_has "$SIZE2: pass" || return 1
  assert_eq 110 "$(gw_data 2 | jq -r '.messages[0].content' | wc -w | tr -d ' ')" || return 1
  assert_eq 3 "$(gw_data 2 | jq -r .max_tokens)" || return 1
  assert_eq 80 "$(gw_data 6 | jq -r '.messages[0].content' | wc -w | tr -d ' ')" || return 1
  assert_output_has "$SIZE6: pass"
}

@test "long input served by small-a is fail" {
  demo
  size_cluster
  gw_served 2 "$POD_S" sim-model-small
  run_script "$SIZE_SCRIPT"
  assert_status 1 || return 1
  assert_output_has "[fail] step 2: expected a standard copy (copy-a or copy-b, sim-model); got small-a (HTTP 200)" || return 1
  assert_output_has "$SIZE2: fail" || return 1
}

@test "long output keeps sim-model is pass" {
  demo
  size_cluster
  run_script "$SIZE_SCRIPT"
  assert_status 0 || return 1
  assert_eq 200 "$(gw_data 3 | jq -r .max_tokens)" || return 1
  assert_output_has "[pass] step 3: expected a standard copy (copy-a or copy-b, sim-model); got copy-a (HTTP 200); per the policy: max_tokens 200 is not under 50, so small-requests did not match and standard keeps the model the request asked for" || return 1
  assert_output_has "$SIZE3: pass" || return 1
}

@test "max_tokens is tested at its exact bound: 49 goes to small-a, 50 keeps sim-model" {
  demo
  size_cluster
  run_script "$SIZE_SCRIPT"
  assert_status 0 || return 1
  assert_eq 49 "$(gw_data 4 | jq -r .max_tokens)" || return 1
  assert_eq 50 "$(gw_data 5 | jq -r .max_tokens)" || return 1
  assert_output_has "$SIZE4: pass" || return 1
  assert_output_has "$SIZE5: pass" || return 1
  assert_output_has "result: all 6 required check(s) passed" || return 1
}

@test "a size step whose simulator was busy after the request is inconclusive" {
  demo
  size_cluster
  # Step 1's re-reads are admin reads 9-14: small-a's are 13 and 14.
  QS=1 kpage 13
  run_script "$SIZE_SCRIPT"
  assert_status 1 || return 1
  assert_output_has "small-a idle after=changed" || return 1
  assert_output_has "[inconclusive] step 1: expected small-a (sim-model-small); got small-a (HTTP 200)" || return 1
  assert_output_has "$SIZE1: inconclusive" || return 1
}

@test "a size run stops unless the size policy as shipped is in effect" {
  demo
  installed
  cheap_pods
  attached cheaper-model-budget "$BUDGET_FIXTURE"
  run_script "$SIZE_SCRIPT"
  assert_status 1 || return 1
  assert_output_has "In effect now: cheaper-model-budget" || return 1
  assert_output_has "the cheaper-model size policy as shipped (policy cheaper-model-size, spec sha256 " || return 1
  assert_output_has "then: just demo cheaper-model policy-apply policies/cheaper-model-size.yaml" || return 1
  refute_log "port-forward"
}

@test "a cheaper-model run stops unless the additions are installed" {
  demo
  cheap_pods
  attached cheaper-model-size "$SIZE_FIXTURE"
  run_script "$SIZE_SCRIPT"
  assert_status 1 || return 1
  assert_output_has "Install them with: just demo cheaper-model additions-install" || return 1
  refute_log "port-forward"
}

# ---- budget: the invariant

@test "budget decision within budget and lowest is pass" {
  inv chosen=small-a 404 0 copy-a=407.742 copy-b=407.742 small-a=400
  assert_eq "pass: small-a is the only candidate within budget" "$output" || return 1
  inv chosen=copy-b 404 0 copy-a=403.5 copy-b=401.742 small-a=406
  assert_eq "pass: copy-b (401.742 ms) is the lowest within budget" "$output"
}

@test "lower eligible candidate lost is fail" {
  inv chosen=copy-a 404 0 copy-a=403.5 copy-b=401.742 small-a=406
  assert_eq "fail: lower eligible candidate copy-b (401.742 ms) lost to copy-a (403.5 ms)" "$output"
}

@test "refusal with every candidate over budget is pass" {
  inv refused 404 0 copy-a=407.742 copy-b=407.742 small-a=406
  assert_eq "pass: every candidate was over the 404 ms budget" "$output"
}

@test "refusal with a candidate in budget is fail" {
  inv refused 404 0 copy-a=407.742 copy-b=401.742 small-a=406
  assert_eq "fail: incorrect refusal, 1 candidate(s) were within the 404 ms budget" "$output"
}

@test "success with every candidate over budget is fail" {
  inv chosen=small-a 404 0 copy-a=407.742 copy-b=407.742 small-a=406
  assert_eq "fail: unexpected success, every candidate was over the 404 ms budget" "$output"
}

# ---- budget: the scenario

@test "budget step 1: small-a, the only candidate within budget, serves the request" {
  demo
  budget_cluster
  run_script "$BUDGET_SCRIPT"
  assert_output_has "preconditions: copy-a above 2 before=settled, copy-b above 2 before=settled, small-a idle before=settled, copy-a above 2 after=settled, copy-b above 2 after=settled, small-a idle after=settled, pods unchanged=settled" || return 1
  assert_output_has "predicted time to first token per candidate (kinference_predicted_ttft_ms, its _sum change over a window holding only this decision; simulated): copy-a 407.742 ms, copy-b 407.742 ms, small-a 400 ms (budget 404 ms)" || return 1
  assert_output_has "invariant (budget 404 ms, tie tolerance 0 ms): pass: small-a is the only candidate within budget" || return 1
  assert_output_has "Kinference's observation event for $RID-budget-1: predicted_ms 400, workerset kpg/small-a" || return 1
  assert_output_has "[pass] step 1: expected small-a, the only candidate within the 404 ms budget; got small-a (HTTP 200); per the policy: copy-a and copy-b were predicted over the 404 ms budget, so over-budget dropped them, and small-a was the only candidate left" || return 1
  assert_output_has "$BUDGET1: pass" || return 1
  assert_eq "budget check b1-standard-busy" "$(gw_data 1 | jq -r '.messages[0].content')" || return 1
  assert_eq sim-model "$(gw_data 1 | jq -r .model)" || return 1
  # The holds: six loops each on copy-a and copy-b before step 1, six on
  # small-a (for sim-model-small) before step 2.
  assert_eq 6 "$(grep -c 'curl POST http://127\.0\.0\.1:41001/v1/chat/completions rid=kpg-[0-9]*-[0-9a-f]*-busy-copy-a-[1-6]-1 ' "$STUB_CALL_LOG")" || return 1
  assert_eq 6 "$(grep -c 'curl POST http://127\.0\.0\.1:41002/v1/chat/completions rid=kpg-[0-9]*-[0-9a-f]*-busy-copy-b-[1-6]-1 ' "$STUB_CALL_LOG")" || return 1
  assert_log 'rid=kpg-[0-9]*-[0-9a-f]*-busy-small-a-1-1 .*"model":"sim-model-small"' || return 1
  [ "$(line_of 'busy-copy-b-6-1 ')" -lt "$(line_of "rid=$RID-budget-1 ")" ] || return 1
  [ "$(line_of "rid=$RID-budget-1 ")" -lt "$(line_of 'busy-small-a-1-1 ')" ] || return 1
  assert_all_dead
}

@test "budget refusal with every candidate over budget and no worker's log holding it is pass" {
  demo
  budget_cluster
  run_script "$BUDGET_SCRIPT"
  assert_status 0 || return 1
  assert_output_has "copy-a 407.742 ms, copy-b 407.742 ms, small-a 406 ms (budget 404 ms)" || return 1
  assert_output_has "invariant (budget 404 ms, tie tolerance 0 ms): pass: every candidate was over the 404 ms budget" || return 1
  assert_log "curl POST http://127\.0\.0\.1:41006/v1/chat/completions rid=$(B2_MARKS before small-a) .*sim-model-small" || return 1
  [ "$(line_of "rid=$(B2_MARKS before copy-a) ")" -lt "$(line_of "rid=$RID-budget-2 ")" ] || return 1
  [ "$(line_of "rid=$(B2_MARKS before small-a) ")" -lt "$(line_of "rid=$RID-budget-2 ")" ] || return 1
  [ "$(line_of "rid=$RID-budget-2 ")" -lt "$(line_of "rid=$(B2_MARKS after copy-b) ")" ] || return 1
  [ "$(line_of "rid=$RID-budget-2 ")" -lt "$(line_of "rid=$(B2_MARKS after small-a) ")" ] || return 1
  assert_output_has "copy-a log for $RID-budget-2, between markers $(B2_MARKS before copy-a) and $(B2_MARKS after copy-a): absent" || return 1
  assert_output_has "copy-b log for $RID-budget-2, between markers $(B2_MARKS before copy-b) and $(B2_MARKS after copy-b): absent" || return 1
  assert_output_has "small-a log for $RID-budget-2, between markers $(B2_MARKS before small-a) and $(B2_MARKS after small-a): absent" || return 1
  assert_output_has "[pass] step 2: expected refused (HTTP 403) by rule $RULE, sent to no worker; got none (HTTP 403, rule $RULE); Kinference reported: every candidate was excluded by rule \`$RULE\` (per the policy: every candidate was predicted over the 404 ms budget, so over-budget dropped them all, and onEmpty is Reject)" || return 1
  assert_output_has "$BUDGET2: pass" || return 1
  assert_output_has 'decision outcome (kinference_policy_decisions_total): {outcome="rejected_on_empty"} +1' || return 1
}

@test "budget refusal with one worker's markers missing is inconclusive, and with the request in a log is fail" {
  demo
  budget_cluster
  sim_log "$POD_S" "	X-Request-Id: $(B2_MARKS after small-a)"
  run_script "$BUDGET_SCRIPT"
  assert_status 1 || return 1
  assert_output_has "small-a log for $RID-budget-2, between markers $(B2_MARKS before small-a) and $(B2_MARKS after small-a): uncovered" || return 1
  assert_output_has "$BUDGET2: inconclusive" || return 1
  rm -f "$STUB_FIXTURES"/*/*.calls
  : > "$STUB_CALL_LOG"
  sim_log "$POD_S" "	X-Request-Id: $(B2_MARKS before small-a)" "	X-Request-Id: $RID-budget-2" "	X-Request-Id: $(B2_MARKS after small-a)"
  run_script "$BUDGET_SCRIPT"
  assert_status 1 || return 1
  assert_output_has "small-a log for $RID-budget-2, between markers $(B2_MARKS before small-a) and $(B2_MARKS after small-a): present" || return 1
  assert_output_has "$BUDGET2: fail" || return 1
}

@test "budget step 3: copy-b released and idle, copy-b serves the request" {
  demo
  budget_cluster
  run_script "$BUDGET_SCRIPT"
  assert_status 0 || return 1
  assert_output_has "preconditions: copy-a above 2 before=settled, copy-b idle before=settled, small-a above 2 before=settled, copy-a above 2 after=settled, copy-b idle after=settled, small-a above 2 after=settled, pods unchanged=settled" || return 1
  assert_output_has "copy-a 407.742 ms, copy-b 401.742 ms, small-a 406 ms (budget 404 ms)" || return 1
  assert_output_has "[pass] step 3: expected copy-b, the only candidate within the 404 ms budget; got copy-b (HTTP 200); per the policy: copy-a and small-a were predicted over the 404 ms budget, so over-budget dropped them, and copy-b was the only candidate left" || return 1
  assert_output_has "$BUDGET3: pass" || return 1
  assert_eq "budget check b3-small-busy" "$(gw_data 3 | jq -r '.messages[0].content')" || return 1
  assert_output_has "result: all 3 required check(s) passed" || return 1
  assert_all_dead
}

@test "a budget decision that went against the invariant is fail" {
  demo
  budget_cluster
  gw_served 3 "$POD_A" sim-model
  run_script "$BUDGET_SCRIPT"
  assert_status 1 || return 1
  assert_output_has "invariant (budget 404 ms, tie tolerance 0 ms): fail: copy-a was over budget (407.742 ms > 404 ms)" || return 1
  assert_output_has "[fail] step 3: expected copy-b, the only candidate within the 404 ms budget; got copy-a (HTTP 200); the policy intended: " || return 1
  assert_output_has "$BUDGET3: fail" || return 1
}

@test "state change between precondition and decision is inconclusive" {
  demo
  budget_cluster
  # Step 1's re-reads are admin reads 15-20: copy-b's are 17 and 18.
  QA=5 QB=1 kpage 17
  run_script "$BUDGET_SCRIPT"
  assert_status 1 || return 1
  assert_output_has "copy-b above 2 after=changed" || return 1
  assert_output_has "[inconclusive] step 1: expected small-a, the only candidate within the 404 ms budget; got small-a (HTTP 200); the policy intended: " || return 1
  assert_output_has "$BUDGET1: inconclusive" || return 1
}

@test "a budget window that is not isolated reports only the destination and Kinference's emitted prediction" {
  demo
  budget_cluster
  # Another pick in step 1's window (snapshot read 14).
  PK=22 CA=11 SA=4407.742 CB=11 SB=4407.742 CS=6 SS=2400 CH=21 MW=1 QA=5 QB=5 kpage 14
  run_script "$BUDGET_SCRIPT"
  assert_status 1 || return 1
  assert_output_has "per-candidate predictions: not shown (the window is not isolated: kinference_picks_total rose by 2, not 1); destination small-a; Kinference's observation event for $RID-budget-1: predicted_ms 400, workerset kpg/small-a" || return 1
  assert_output_has "invariant: not checked: no per-candidate predictions for this decision" || return 1
  assert_output_has "$BUDGET1: inconclusive" || return 1
}

@test "a budget step whose predictions do not set up a single survivor is inconclusive" {
  demo
  budget_cluster
  # Step 1 as if copy-a were idle: both copy-a and small-a within budget.
  PK=21 CA=11 SA=4401.742 CB=11 SB=4407.742 CS=6 SS=2400 CH=21 MW=1 QA=5 QB=5 kpage 14 15 16 17 18 19 20
  run_script "$BUDGET_SCRIPT"
  assert_status 1 || return 1
  assert_output_has "invariant (budget 404 ms, tie tolerance 0 ms): pass: small-a (400 ms) is the lowest within budget" || return 1
  assert_output_has "setup: not met: this step needs small-a alone within the 404 ms budget" || return 1
  assert_output_has "$BUDGET1: inconclusive" || return 1
}

@test "small model winning is a finding never scored" {
  demo
  budget_cluster
  run_script "$BUDGET_SCRIPT"
  assert_status 0 || return 1
  assert_output_has "capability finding: cheaper-model budget step 1: which model served: the small model, sim-model-small (small-a)" || return 1
  assert_output_has "capability finding: cheaper-model budget step 3: which model served: the standard model, sim-model (copy-b)" || return 1
  assert_output_has "result: all 3 required check(s) passed (findings are reported, never scored)" || return 1
  [ "$(grep -c '^required check: ' <<<"$output")" -eq 3 ] || return 1
  assert_output_lacks "required check: cheaper-model budget step 1: which model"
}

@test "the budget scenario sends exactly the three single-survivor decisions, with no all-idle step" {
  demo
  budget_cluster
  run_script "$BUDGET_SCRIPT"
  assert_status 0 || return 1
  [ "$(grep -c "^curl POST http://$GW " "$STUB_CALL_LOG")" -eq 3 ] || return 1
  assert_eq "budget check b2-all-busy" "$(gw_data 2 | jq -r '.messages[0].content')"
}

@test "a budget run stops before any request when Kinference's Deployment is missing" {
  demo
  budget_cluster
  reply kubectl "get deployments.apps kinference -n kpg --ignore-not-found -o name" ""
  run_script "$BUDGET_SCRIPT"
  assert_status 1 || return 1
  assert_output_has "Kinference's Deployment kinference is not in namespace kpg" || return 1
  refute_log "port-forward" || return 1
  refute_log "curl POST http://$GW "
}

@test "a budget run stops unless the budget policy as shipped is in effect" {
  demo
  installed
  cheap_pods
  attached cheaper-model-size "$SIZE_FIXTURE"
  run_script "$BUDGET_SCRIPT"
  assert_status 1 || return 1
  assert_output_has "In effect now: cheaper-model-size" || return 1
  assert_output_has "then: just demo cheaper-model policy-apply policies/cheaper-model-budget.yaml" || return 1
  refute_log "port-forward"
}

# ---- demo files

@test "README labels cost as illustrative and size as the heuristic" {
  local text
  text="$(tr '\n' ' ' < "$README" | tr -s ' ')"
  grep -qF '"less expensive" is an illustrative assumption' <<<"$text" || { echo "no illustrative-assumption label" >&2; return 1; }
  grep -qF 'Request size is the chosen heuristic: it is not evidence that a prompt is simple, or that the small model suits it.' <<<"$text" || return 1
  grep -qF 'Matching on size stands in for "simple prompts" until semantic classification ships.' <<<"$text" || return 1
  grep -qF 'selects by predicted speed, not by cost' <<<"$text" || return 1
  grep -qF 'Only single-survivor decisions are shown' <<<"$text" || return 1
  grep -qF 'Kinference reported: "tokenize failed; picking on load alone"' <<<"$text" || return 1
  grep -qF 'made from load alone, without the prompt' <<<"$text" || return 1
  grep -qF 'must be re-derived if the prompts or the simulator settings change' <<<"$text" || return 1
  grep -qF 'a functional test, not a benchmark' <<<"$text" || return 1
  grep -qF 'InvalidTerm' <<<"$text" || return 1
  grep -qF 'replaces whichever policy was attached' <<<"$text" || return 1
  grep -qF 'fail closed' <<<"$text" || return 1
  grep -qF "Kinference reported: \"$REFUSAL\"" <<<"$text" || return 1
  [ "$(grep -ciE 'the[[:space:]]+lab([^a-z]|$)|AI gateway|production-ready' "$README")" -eq 0 ]
}

@test "the cheaper-model README names every recipe, is a teaching demo and says timings are simulated" {
  local recipes r
  recipes="$(awk '/^[a-z][a-z-]*( [A-Z]+=[^:]*)?:/ { sub(/[ :].*/, ""); print }' "$DEMO_SRC/Justfile")"
  [ -n "$recipes" ] || { echo "no recipes found in $DEMO_SRC/Justfile" >&2; return 1; }
  for r in $recipes; do
    grep -qF "just demo cheaper-model $r" "$README" ||
      { echo "the cheaper-model README does not name: just demo cheaper-model $r" >&2; return 1; }
  done
  grep -qF '**Timings are simulated.**' "$README" || return 1
  grep -qF 'This is a teaching demo, not a deployment blueprint.' "$README" || return 1
  grep -qF '](../routing-policy/PRODUCTION-NOTES.md)' "$README" || return 1
  refute_file "$DEMO_SRC/PRODUCTION-NOTES.md" || return 1
}

@test "the cheaper-model sample report is a recorded size run, never the held-back budget scenario" {
  local sample text
  sample="$(awk '/^## Sample report/{p=1; next} /^## /{p=0} p' "$README")"
  [ -n "$sample" ] || { echo "README has no Sample report section" >&2; return 1; }
  text="$(tr '\n' ' ' <<<"$sample" | tr -s ' ')"
  grep -qF 'This sample is a recorded run on these pins: an acceptance run of the size scenario' <<<"$text" || return 1
  grep -qF '== scenario size (context kind-pg-accept, namespace kinference-playground)' <<<"$sample" || return 1
  grep -qF 'result: all 6 required check(s) passed' <<<"$sample" || return 1
  grep -qF "$HELD_BACK" <<<"$text" || { echo "the sample section does not say: $HELD_BACK" >&2; return 1; }
  if grep -qE 'scenario budget|budget\.sh|cheaper-model budget step|stubbed' <<<"$sample"; then
    echo "the sample section still shows a budget report or a stubbed sample" >&2; return 1
  fi
}

@test "just run with an unknown scenario lists size and budget before reading any config" {
  command -v just > /dev/null || skip "just is not installed"
  run just --justfile "$DEMO_SRC/Justfile" --working-directory "$DEMO_SRC" run no-such
  assert_status 1 || return 1
  assert_output_has "unknown scenario 'no-such'; the scenarios are: budget size" || return 1
}

# The budget scenario is held back: in 4 of 7 recorded runs on a kind
# cluster its refusal step was inconclusive, because a model server's log
# rotated during the step. Every place that presents it says so, and its
# troubleshooting does not send the reader to run it again and again.
HELD_BACK='The budget scenario is held back'
HELD_WHY='logs rotate'
# What was observed, word for word wherever the frequency comes up (the
# README's section 6 and troubleshooting, and the site overview): a count of
# recorded runs, never a frequency such as "usually" or "often".
HELD_SEEN="4 of 7 recorded runs on a kind cluster, step 2 was inconclusive because a worker's log rotated inside the step"

@test "the cheaper-model README states the observed rotation count, not a frequency" {
  local sec6 tr
  sec6="$(awk '/^## 6\. /{p=1; next} /^## /{p=0} p' "$README" | tr '\n' ' ' | tr -s ' ')"
  tr="$(awk '/^## Troubleshooting/{p=1; next} /^## /{p=0} p' "$README" | tr '\n' ' ' | tr -s ' ')"
  grep -qF "$HELD_SEEN" <<<"$sec6" || { echo "section 6 does not say: $HELD_SEEN" >&2; return 1; }
  grep -qF "$HELD_SEEN" <<<"$tr" || { echo "troubleshooting does not say: $HELD_SEEN" >&2; return 1; }
  if grep -qiE '\b(usually|often|typically|frequently|mostly|rarely)\b' <<<"$sec6 $tr"; then
    echo "section 6 or troubleshooting states a frequency, not the observed count" >&2; return 1
  fi
}

@test "the cheaper-model README marks the budget scenario as held back, with the reason" {
  local text sec6
  text="$(tr '\n' ' ' < "$README" | tr -s ' ')"
  grep -qF "$HELD_BACK" <<<"$text" || { echo "README does not say: $HELD_BACK" >&2; return 1; }
  grep -qF "$HELD_WHY" <<<"$text" || { echo "README does not give the reason: $HELD_WHY" >&2; return 1; }
  sec6="$(awk '/^## 6\. /{p=1; next} /^## /{p=0} p' "$README" | tr '\n' ' ' | tr -s ' ')"
  grep -qF "$HELD_BACK" <<<"$sec6" || { echo "section 6 does not say: $HELD_BACK" >&2; return 1; }
}

@test "the cheaper-model troubleshooting does not tell the reader to rerun an uncovered budget step" {
  local tr
  tr="$(awk '/^## Troubleshooting/{p=1; next} /^## /{p=0} p' "$README" | tr '\n' ' ' | tr -s ' ')"
  grep -qF "$HELD_BACK" <<<"$tr" || { echo "troubleshooting does not say: $HELD_BACK" >&2; return 1; }
  if grep -qE 'uncovered[^*]*\. Run the scenario again' <<<"$tr"; then
    echo "troubleshooting still says to run the scenario again for an uncovered step" >&2; return 1
  fi
}

@test "the top-level README's demo table marks the budget scenario as held back" {
  local row
  row="$(grep -F '[cheaper-model](demos/cheaper-model/)' "$REPO_ROOT/README.md")"
  grep -qiF 'held back' <<<"$row" || { echo "the README row does not say the budget scenario is held back: $row" >&2; return 1; }
}
