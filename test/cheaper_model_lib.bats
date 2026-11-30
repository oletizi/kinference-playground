load cheaper_model_helpers

# lib/scenario_cheaper.sh, the cheaper-model demo's pinned policy, small
# model and prediction reader, and the demo's policy, additions and routing
# profile. Every assertion stands on its own line and uses a failing helper
# (see test/helpers.bash).

# lib <shell>: run with lib/scenario.sh, lib/findings.sh, lib/scenario_run.sh
# and lib/scenario_cheaper.sh loaded.
lib() {
  run env PATH="$REPO_ROOT/test/stubs/fixed:$REPO_ROOT/test/stubs/scenario:$REPO_ROOT/test/stubs:/usr/bin:/bin" bash -c \
    "source '$REPO_ROOT/lib/common.sh'; source '$REPO_ROOT/lib/policy.sh'; source '$REPO_ROOT/lib/scenario.sh'; source '$REPO_ROOT/lib/findings.sh'; source '$REPO_ROOT/lib/scenario_run.sh'; source '$REPO_ROOT/lib/scenario_cheaper.sh'; NAMESPACE=kpg; GATEWAY_LOCAL_PORT=$GW_PORT; MODEL_NAME=sim-model; $1"
}

@test "scn_page_lines prints every sample of one metric, sorted" {
  lib "scn_page_lines kinference_policy_rule_matches_total 'kinference_policy_rule_matches_total{rule=\"standard\"} 2
kinference_policy_rule_matches_total{rule=\"simple-consider-cheaper\"} 1
# HELP x
kinference_picks_total{outcome=\"ok\"} 9'"
  assert_status 0 || return 1
  assert_eq 'kinference_policy_rule_matches_total{rule="simple-consider-cheaper"} 1
kinference_policy_rule_matches_total{rule="standard"} 2' "$output"
}

# predictions_page <picks> <copy-a count> <copy-a sum> <small-a count> <small-a sum>
predictions_page() {
  printf '%s\n' "kinference_picks_total{api=\"chat_completions\",outcome=\"ok\"} $1" \
    "kinference_picks_total{api=\"messages\",outcome=\"ok\"} 0" \
    "kinference_predicted_ttft_ms_count{model=\"sim-model\",worker=\"10.244.0.11:8000\"} $2" \
    "kinference_predicted_ttft_ms_sum{model=\"sim-model\",worker=\"10.244.0.11:8000\"} $3" \
    "kinference_predicted_ttft_ms_count{model=\"sim-model-small\",worker=\"10.244.0.20:8000\"} $4" \
    "kinference_predicted_ttft_ms_sum{model=\"sim-model-small\",worker=\"10.244.0.20:8000\"} $5"
}

@test "scn_predictions_line: each candidate's prediction for one isolated pick, rounded to whole ms" {
  lib "scn_predictions_line '$(predictions_page 4 3 1203 2 400)' '$(predictions_page 5 4 1604.4375 3 600.2)' copy-a=10.244.0.11 small-a=10.244.0.20"
  assert_status 0 || return 1
  assert_eq "copy-a 401 ms, small-a 200 ms" "$output"
}

@test "scn_predictions_line: a simulator whose series did not move was not a candidate" {
  lib "scn_predictions_line '$(predictions_page 4 3 1203 2 400)' '$(predictions_page 5 4 1661 2 400)' copy-a=10.244.0.11 small-a=10.244.0.20"
  assert_status 0 || return 1
  assert_eq "copy-a 458 ms, small-a none" "$output"
}

@test "scn_predictions_line: a series absent before the request counts from zero" {
  lib "scn_predictions_line 'kinference_picks_total{outcome=\"ok\"} 0' '$(predictions_page 1 1 401 1 200)' copy-a=10.244.0.11 small-a=10.244.0.20"
  assert_status 0 || return 1
  assert_eq "copy-a 401 ms, small-a 200 ms" "$output"
}

@test "scn_predictions_line: not shown unless exactly one pick moved every series by one" {
  lib "scn_predictions_line '$(predictions_page 4 3 1203 2 400)' '$(predictions_page 6 5 2005 4 800)' copy-a=10.244.0.11 small-a=10.244.0.20"
  assert_status 0 || return 1
  assert_eq "not shown: kinference_picks_total rose by 2, not 1; copy-a: a series moved by 2; small-a: a series moved by 2" "$output" || return 1
  lib "scn_predictions_line '$(predictions_page 4 3 1203 2 400)' '$(predictions_page 5 3 1203 2 400)' copy-a=10.244.0.11 small-a=10.244.0.20"
  assert_eq "not shown: no candidate's series moved" "$output"
}

@test "scn_predictions_line refuses a simulator given without its pod IP" {
  lib "scn_predictions_line 'x 1' 'x 2' copy-a"
  assert_status 1 || return 1
  assert_output_has "usage: scn_predictions_line"
}

@test "the cheaper-model library defines no latency-budget or size pieces" {
  lib "declare -F | awk '{print \$3}' | grep -iE 'budget|invariant|candidate_predictions|observed_prediction|kinference_deployment|size' || echo none"
  assert_status 0 || return 1
  assert_eq none "$output" || return 1
  lib "compgen -v | grep -E 'BUDGET|TIE_MS|SCN_KINFERENCE_DEPLOYMENT|CHEAP_SIZE' || echo none"
  assert_eq none "$output"
}

@test "the cheaper-model policy's pinned spec hash is the hash of the shipped spec fixture" {
  local h
  h="$(bash -c "source '$REPO_ROOT/lib/common.sh'; source '$REPO_ROOT/lib/scenario_cheaper.sh'; printf '%s' \"\$SCN_CHEAP_SPEC_SHA256\"")" || return 1
  assert_eq "$h" "$(jq -cS . "$POLICY_FIXTURE" | shasum -a 256 | cut -d' ' -f1)"
}

@test "the shipped spec fixture is the spec of the policy file as kubectl reads it" {
  local k parsed
  k="$(command -v kubectl)" || { echo "kubectl is needed to read the cheaper-model policy" >&2; return 1; }
  parsed="$("$k" annotate --local -f "$DEMO_SRC/policies/cheaper-model.yaml" -o json kinference-playground-parse- | jq -cS '.spec')" || return 1
  assert_eq "$(jq -cS . "$POLICY_FIXTURE")" "$parsed"
}

@test "the policy is named cheaper-model, and the library pins that name" {
  assert_eq cheaper-model "$(awk '/^metadata:/ { m = 1 } m && /^  name:/ { print $2; exit }' "$DEMO_SRC/policies/cheaper-model.yaml")" || return 1
  assert_eq cheaper-model "$(bash -c "source '$REPO_ROOT/lib/common.sh'; source '$REPO_ROOT/lib/scenario_cheaper.sh'; printf '%s' \"\$SCN_CHEAP_NAME\"")"
}

@test "the policy has Buoyant's shape: the expensive model and a tenant in one match, both models considered, PredictedTTFT" {
  assert_eq 1 "$(jq '.rules | length' "$POLICY_FIXTURE")" || return 1
  assert_eq '[{"model":"sim-model","tenant":"cheap-app"}]' "$(jq -cS '.rules[0].matches' "$POLICY_FIXTURE")" || return 1
  assert_eq '[{"backends":{"type":"Local"},"models":{"names":["sim-model-small","sim-model"]}}]' \
    "$(jq -cS '.rules[0].route.consider' "$POLICY_FIXTURE")" || return 1
  assert_eq '[{"minimize":"PredictedTTFT","type":"Local"}]' "$(jq -cS '.rules[0].route.select' "$POLICY_FIXTURE")" || return 1
  assert_eq Reject "$(jq -r '.rules[0].route.onEmpty' "$POLICY_FIXTURE")" || return 1
  assert_eq ServeLocal "$(jq -r '.unmatched' "$POLICY_FIXTURE")"
}

@test "the small-a additions follow the additions rules and use the smaller-model profile" {
  local t="$DEMO_SRC/additions/10-small.yaml.tmpl"
  assert_file "$t" || return 1
  [ "$(ls "$DEMO_SRC/additions")" = 10-small.yaml.tmpl ] || return 1
  [ "$(grep -c 'namespace: \${NAMESPACE}' "$t")" -eq 3 ] || return 1
  grep -qF 'app.kubernetes.io/component: model-server-copy' "$t" || return 1
  grep -qF -- '--model=sim-model-small' "$t" || return 1
  grep -qF -- '--enable-sleep-mode' "$t" || return 1
  grep -qF 'VLLM_SERVER_DEV_MODE' "$t" || return 1
  grep -qF -- '- {name: sim-model-small}' "$t" || return 1
  assert_eq 'profile: smaller-model' "$(grep -E '^  profile:' "$t" | sed 's/^ *//')" || return 1
  # The pod template carries the name label the scenarios select pods by.
  [ "$(awk '/^kind: Deployment/ { d = 1 } d && /template:/ { t = 1 } t && /app.kubernetes.io\/name: small-a/ { print "yes"; exit }' "$t")" = yes ] || return 1
  grep -qF 'source "$(pg_base_dir)/pins.env"' "$DEMO_SRC/Justfile"
}

@test "small-a's simulated prefill is faster than the base copies'" {
  local t="$DEMO_SRC/additions/10-small.yaml.tmpl" c="$REPO_ROOT/base/manifests/copy.yaml.tmpl"
  assert_eq '--prefill-overhead=200ms' "$(grep -oE -- '--prefill-overhead=[0-9]+ms' "$c")" || return 1
  assert_eq '--prefill-time-per-token=2ms' "$(grep -oE -- '--prefill-time-per-token=[0-9]+ms' "$c")" || return 1
  assert_eq '--prefill-overhead=100ms' "$(grep -oE -- '--prefill-overhead=[0-9]+ms' "$t")" || return 1
  assert_eq '--prefill-time-per-token=1ms' "$(grep -oE -- '--prefill-time-per-token=[0-9]+ms' "$t")"
}
