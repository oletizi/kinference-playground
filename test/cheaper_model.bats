load cheaper_model_helpers

# The cheaper-model demo (demos/cheaper-model): its size scenario run against
# the stubs, and its README. Every assertion stands on its own line and uses a
# failing helper (see test/helpers.bash). The library's pieces are in
# cheaper_model_lib.bats.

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
  attached batch-headroom "$REPO_ROOT/test/fixtures/batch-headroom-policy.spec.json"
  run_script "$SIZE_SCRIPT"
  assert_status 1 || return 1
  assert_output_has "In effect now: batch-headroom" || return 1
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

# ---- the demo has one scenario

@test "size is the cheaper-model demo's only scenario and its only policy" {
  assert_eq "prelude.sh size.sh" "$(cd "$DEMO_SRC/scenarios" && ls -- *.sh | tr '\n' ' ' | sed 's/ $//')" || return 1
  assert_eq cheaper-model-size.yaml "$(ls "$DEMO_SRC/policies")" || return 1
  refute_file "$REPO_ROOT/lib/scenario_budget.sh" || return 1
  refute_file "$REPO_ROOT/test/fixtures/cheaper-model-budget-policy.spec.json" || return 1
  [ -z "$(cd "$DEMO_SRC/scenarios/prompts" && ls | grep -i budget)" ]
}

@test "just run with an unknown scenario lists size alone before reading any config" {
  command -v just > /dev/null || skip "just is not installed"
  run just --justfile "$DEMO_SRC/Justfile" --working-directory "$DEMO_SRC" run no-such
  assert_status 1 || return 1
  assert_output_has "unknown scenario 'no-such'; the scenarios are: size (" || return 1
}

# ---- demo files

@test "README labels cost as illustrative and size as the heuristic" {
  local text
  text="$(tr '\n' ' ' < "$README" | tr -s ' ')"
  grep -qF '"less expensive" is an illustrative assumption' <<<"$text" || { echo "no illustrative-assumption label" >&2; return 1; }
  grep -qF 'Request size is the chosen heuristic: it is not evidence that a prompt is simple, or that the small model suits it.' <<<"$text" || return 1
  grep -qF 'replaces whichever policy was attached' <<<"$text" || return 1
  grep -qF 'fail closed' <<<"$text" || return 1
  [ "$(grep -ciE 'the[[:space:]]+lab([^a-z]|$)|AI gateway|production-ready' "$README")" -eq 0 ]
}

@test "the cheaper-model README describes the size scenario only" {
  if grep -niE 'budget|held back|latency' "$README"; then
    echo "the README still describes a budget scenario (lines above)" >&2; return 1
  fi
  # Sections are numbered 1, 2, 3, ... with no gap.
  assert_eq "$(grep -oE '^## [0-9]+\.' "$README" | grep -oE '[0-9]+' | tr '\n' ' ')" \
    "$(seq 1 "$(grep -cE '^## [0-9]+\. ' "$README")" | tr '\n' ' ')"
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

@test "the cheaper-model sample report is a recorded size run" {
  local sample text
  sample="$(awk '/^## Sample report/{p=1; next} /^## /{p=0} p' "$README")"
  [ -n "$sample" ] || { echo "README has no Sample report section" >&2; return 1; }
  text="$(tr '\n' ' ' <<<"$sample" | tr -s ' ')"
  grep -qF 'This sample is a recorded run on these pins: an acceptance run of the size scenario' <<<"$text" || return 1
  grep -qF '== scenario size (context kind-pg-accept, namespace kinference-playground)' <<<"$sample" || return 1
  grep -qF 'result: all 6 required check(s) passed' <<<"$sample" || return 1
  if grep -qE 'stubbed' <<<"$sample"; then
    echo "the sample section shows a stubbed sample" >&2; return 1
  fi
}

@test "the top-level README's demo table describes cheaper-model by size only" {
  local row
  row="$(grep -F '[cheaper-model](demos/cheaper-model/)' "$REPO_ROOT/README.md")"
  [ -n "$row" ] || { echo "the README has no cheaper-model row" >&2; return 1; }
  if grep -qiE 'budget|held back' <<<"$row"; then
    echo "the README row still describes a budget scenario: $row" >&2; return 1
  fi
}
