load cheaper_model_helpers

# The cheaper-model demo (demos/cheaper-model): its simple-prompts scenario
# run against the stubs, and its README. Every assertion stands on its own
# line and uses a failing helper (see test/helpers.bash). The library's
# pieces are in cheaper_model_lib.bats.

CHEAP_WHY="tenant cheap-app asked for sim-model, so simple-consider-cheaper matched: it considers sim-model-small and sim-model and selects the copy with the lowest predicted time to first token, and small-a's routing profile (smaller-model) predicts lower"
OTHER_WHY="tenant research matches no rule, so the request is served locally with the model it asked for (unmatched: ServeLocal)"
PRE_OK="preconditions: caches reset=verified, copy-a idle before=settled, copy-b idle before=settled, small-a idle before=settled, copy-a idle after=settled, copy-b idle after=settled, small-a idle after=settled, pods unchanged=settled"

# ---- simple-prompts

@test "a short cheap-app request served by small-a is pass" {
  demo
  simple_cluster
  run_script "$SCRIPT"
  assert_status 0 || return 1
  assert_output_has "$PRE_OK" || return 1
  assert_output_has "[pass] step 1: expected small-a (sim-model-small); got small-a (HTTP 200); per the policy: $CHEAP_WHY" || return 1
  assert_output_has "$STEP1: pass" || return 1
  assert_log "curl POST http://$GW rid=$RID-simple-1 tenant=cheap-app " || return 1
  assert_eq '{"model":"sim-model","content":"simple prompt check one","turns":1}' \
    "$(gw_data 1 | jq -c '{model, content: .messages[0].content, turns: (.messages | length)}')" || return 1
  assert_output_has 'rule matches (kinference_policy_rule_matches_total): {rule="simple-consider-cheaper"} +1 (a counter over all of Kinference'"'"'s traffic; shown, not scored)' || return 1
  assert_output_has "capability finding: cheaper-model simple-prompts step 1: the response's model field, for a request for sim-model served by small-a: names sim-model-small, the model small-a serves, not sim-model" || return 1
  assert_all_dead
}

@test "each step shows every candidate's predicted time to first token, never scored" {
  demo
  simple_cluster
  run_script "$SCRIPT"
  assert_status 0 || return 1
  assert_output_has "  predicted time to first token (kinference_predicted_ttft_ms; shown, not scored): copy-a 401 ms, copy-b 401 ms, small-a 200 ms" || return 1
  assert_output_has "  predicted time to first token (kinference_predicted_ttft_ms; shown, not scored): copy-a 458 ms, copy-b 458 ms, small-a 200 ms" || return 1
  assert_output_has "  predicted time to first token (kinference_predicted_ttft_ms; shown, not scored): copy-a 458 ms, copy-b 458 ms, small-a none" || return 1
  case "$output" in *"required check: cheaper-model simple-prompts step 1: predicted"*) echo "a prediction was scored" >&2; return 1 ;; esac
}

@test "a prediction window with another pick in it is not shown, and the step is still scored" {
  demo
  simple_cluster
  PK=2 MS=1 NA=2 NB=2 NS=2 TA=802 TB=802 TS=400 kpage "$(step_after 1)"
  run_script "$SCRIPT"
  assert_status 0 || return 1
  assert_output_has "  predicted time to first token (kinference_predicted_ttft_ms; shown, not scored): not shown: kinference_picks_total rose by 2, not 1; copy-a: a series moved by 2; copy-b: a series moved by 2; small-a: a series moved by 2" || return 1
  assert_output_has "$STEP1: pass"
}

@test "a multi-turn cheap-app conversation is sent turn for turn and served by small-a" {
  demo
  simple_cluster
  run_script "$SCRIPT"
  assert_status 0 || return 1
  assert_log "curl POST http://$GW rid=$RID-simple-2 tenant=cheap-app " || return 1
  assert_eq 'user assistant user assistant user' "$(gw_data 2 | jq -r '[.messages[].role] | join(" ")')" || return 1
  assert_eq 300 "$(gw_data 2 | jq -r '[.messages[].content] | join(" ")' | wc -w | tr -d ' ')" || return 1
  assert_eq sim-model "$(gw_data 2 | jq -r .model)" || return 1
  assert_output_has "[pass] step 2: expected small-a (sim-model-small); got small-a (HTTP 200); per the policy: $CHEAP_WHY" || return 1
  assert_output_has "$STEP2: pass"
}

@test "the same kind of conversation from tenant research keeps sim-model on a standard copy" {
  demo
  simple_cluster
  run_script "$SCRIPT"
  assert_status 0 || return 1
  assert_log "curl POST http://$GW rid=$RID-simple-3 tenant=research " || return 1
  assert_eq 'user assistant user assistant user' "$(gw_data 3 | jq -r '[.messages[].role] | join(" ")')" || return 1
  assert_eq 300 "$(gw_data 3 | jq -r '[.messages[].content] | join(" ")' | wc -w | tr -d ' ')" || return 1
  assert_output_has "[pass] step 3: expected a standard copy (copy-a or copy-b, sim-model); got copy-a (HTTP 200); per the policy: $OTHER_WHY" || return 1
  assert_output_has 'rule matches (kinference_policy_rule_matches_total): no outcome moved (a counter over all of Kinference'"'"'s traffic; shown, not scored)' || return 1
  assert_output_has "$STEP3: pass" || return 1
  assert_output_has "result: all 3 required check(s) passed"
}

@test "every step's prompt is its own: no word of one appears in another" {
  local p="$DEMO_SRC/scenarios/prompts" a b c
  a="$(tr -s ' \n' '\n\n' < "$p/simple-short.txt" | sort -u)"
  b="$(jq -r '.[].content' "$p/simple-conversation.messages.json" | tr -s ' \n' '\n\n' | sort -u)"
  c="$(jq -r '.[].content' "$p/other-tenant-conversation.messages.json" | tr -s ' \n' '\n\n' | sort -u)"
  assert_eq "" "$(comm -12 <(echo "$a") <(echo "$b"))" || return 1
  assert_eq "" "$(comm -12 <(echo "$a") <(echo "$c"))" || return 1
  assert_eq "" "$(comm -12 <(echo "$b") <(echo "$c"))"
}

@test "a short request served by a standard copy is fail" {
  demo
  simple_cluster
  gw_served 1 "$POD_A" sim-model
  run_script "$SCRIPT"
  assert_status 1 || return 1
  assert_output_has "[fail] step 1: expected small-a (sim-model-small); got copy-a (HTTP 200); the policy intended: " || return 1
  assert_output_has "$STEP1: fail"
}

@test "a research conversation served by small-a is fail" {
  demo
  simple_cluster
  gw_served 3 "$POD_S" sim-model-small
  run_script "$SCRIPT"
  assert_status 1 || return 1
  assert_output_has "[fail] step 3: expected a standard copy (copy-a or copy-b, sim-model); got small-a (HTTP 200)" || return 1
  assert_output_has "$STEP3: fail"
}

@test "a step whose simulator was busy after the request is inconclusive" {
  demo
  simple_cluster
  # Step 1's re-reads are admin reads 10-15: small-a's are 14 and 15.
  QS=1 kpage 14
  run_script "$SCRIPT"
  assert_status 1 || return 1
  assert_output_has "small-a idle after=changed" || return 1
  assert_output_has "[inconclusive] step 1: expected small-a (sim-model-small); got small-a (HTTP 200)" || return 1
  assert_output_has "$STEP1: inconclusive"
}

@test "caches that did not reset make every step inconclusive" {
  demo
  simple_cluster
  BLOCKS=4 kpage 1
  run_script "$SCRIPT"
  assert_status 1 || return 1
  assert_output_has "caches reset=unverified" || return 1
  assert_output_has "$STEP1: inconclusive" || return 1
  assert_output_has "$STEP2: inconclusive" || return 1
  assert_output_has "$STEP3: inconclusive"
}

@test "a run stops unless the cheaper-model policy as shipped is in effect" {
  demo
  installed
  cheap_pods
  attached batch-headroom "$REPO_ROOT/test/fixtures/batch-headroom-policy.spec.json"
  run_script "$SCRIPT"
  assert_status 1 || return 1
  assert_output_has "In effect now: batch-headroom" || return 1
  assert_output_has "the cheaper-model policy as shipped (policy cheaper-model, spec sha256 " || return 1
  assert_output_has "then: just demo cheaper-model policy-apply policies/cheaper-model.yaml" || return 1
  refute_log "port-forward"
}

@test "a cheaper-model run stops unless the additions are installed" {
  demo
  cheap_pods
  attached cheaper-model "$POLICY_FIXTURE"
  run_script "$SCRIPT"
  assert_status 1 || return 1
  assert_output_has "Install them with: just demo cheaper-model additions-install" || return 1
  refute_log "port-forward"
}

# ---- the demo has one scenario

@test "simple-prompts is the cheaper-model demo's only scenario and cheaper-model its only policy" {
  assert_eq "prelude.sh simple-prompts.sh" "$(cd "$DEMO_SRC/scenarios" && ls -- *.sh | tr '\n' ' ' | sed 's/ $//')" || return 1
  assert_eq cheaper-model.yaml "$(ls "$DEMO_SRC/policies")" || return 1
  assert_eq "README.md other-tenant-conversation.messages.json simple-conversation.messages.json simple-short.txt" \
    "$(cd "$DEMO_SRC/scenarios/prompts" && ls | LC_ALL=C sort | tr '\n' ' ' | sed 's/ $//')" || return 1
  refute_file "$REPO_ROOT/lib/scenario_budget.sh" || return 1
  refute_file "$REPO_ROOT/test/fixtures/cheaper-model-budget-policy.spec.json" || return 1
  refute_file "$REPO_ROOT/test/fixtures/cheaper-model-size-policy.spec.json"
}

@test "the Justfile's defaults are the cheaper-model policy and the simple-prompts scenario" {
  local j="$DEMO_SRC/Justfile"
  assert_eq 3 "$(grep -cE '^(policy-check|policy-apply|listing) FILE="policies/cheaper-model\.yaml":' "$j")" || return 1
  grep -qE '^run SCENARIO="simple-prompts":' "$j" || return 1
  if grep -niE 'size' "$j"; then echo "the Justfile still names the size scenario or policy" >&2; return 1; fi
}

@test "just run with an unknown scenario lists simple-prompts alone before reading any config" {
  command -v just > /dev/null || skip "just is not installed"
  run just --justfile "$DEMO_SRC/Justfile" --working-directory "$DEMO_SRC" run no-such
  assert_status 1 || return 1
  assert_output_has "unknown scenario 'no-such'; the scenarios are: simple-prompts (" || return 1
}

# ---- demo files

@test "README labels cost as illustrative and the tenant match as the stand-in for a simple prompt" {
  local text
  text="$(tr '\n' ' ' < "$README" | tr -s ' ')"
  grep -qF '"Cheaper" and "less expensive" are illustrative labels: two simulator model names and two routing profiles establish neither real cost nor answer quality.' <<<"$text" ||
    { echo "no illustrative-label sentence" >&2; return 1; }
  grep -qF 'The tenant match stands in for identifying a simple prompt.' <<<"$text" || return 1
  grep -qF 'Send the simple prompts to less expensive models' <<<"$text" || return 1
  grep -qF 'replaces whichever policy was attached' <<<"$text" || return 1
  grep -qF 'fail closed' <<<"$text" || return 1
  [ "$(grep -ciE 'the[[:space:]]+lab([^a-z]|$)|AI gateway|production-ready' "$README")" -eq 0 ]
}

@test "the cheaper-model README describes the simple-prompts scenario only and says nothing about caching or tokenizing" {
  if grep -niE 'budget|held back|size|max_tokens under|warm|tokeniz|known limit|[^a-z]yet([^a-z]|$)' "$README"; then
    echo "the README describes something this demo does not show (lines above)" >&2; return 1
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

@test "the cheaper-model sample report is a recorded simple-prompts run" {
  local sample text
  sample="$(awk '/^## Sample report/{p=1; next} /^## /{p=0} p' "$README")"
  [ -n "$sample" ] || { echo "README has no Sample report section" >&2; return 1; }
  text="$(tr '\n' ' ' <<<"$sample" | tr -s ' ')"
  grep -qF 'This sample is a recorded run on these pins: an acceptance run of the simple-prompts scenario' <<<"$text" || return 1
  grep -qF '== scenario simple-prompts (context kind-pg-accept, namespace kinference-playground)' <<<"$sample" || return 1
  grep -qF 'result: all 3 required check(s) passed' <<<"$sample" || return 1
  if grep -qE 'stubbed' <<<"$sample"; then
    echo "the sample section shows a stubbed sample" >&2; return 1
  fi
}

@test "the top-level README's demo table describes cheaper-model by simple prompts, not size" {
  local row
  row="$(grep -F '[cheaper-model](demos/cheaper-model/)' "$REPO_ROOT/README.md")"
  [ -n "$row" ] || { echo "the README has no cheaper-model row" >&2; return 1; }
  if grep -qiE 'budget|held back|fits within|limits' <<<"$row"; then
    echo "the README row still describes an earlier scenario: $row" >&2; return 1
  fi
  grep -qiE 'simple' <<<"$row"
}
