load cheaper_model_helpers

# lib/scenario_cheaper.sh, the cheaper-model demo's pinned size policy and
# small model, and the demo's policy and additions files. Every assertion
# stands on its own line and uses a failing helper (see test/helpers.bash).

# lib <shell>: run with lib/scenario.sh, lib/findings.sh, lib/scenario_run.sh
# and lib/scenario_cheaper.sh loaded.
lib() {
  run env PATH="$REPO_ROOT/test/stubs/fixed:$REPO_ROOT/test/stubs/scenario:$REPO_ROOT/test/stubs:/usr/bin:/bin" bash -c \
    "source '$REPO_ROOT/lib/common.sh'; source '$REPO_ROOT/lib/policy.sh'; source '$REPO_ROOT/lib/scenario.sh'; source '$REPO_ROOT/lib/findings.sh'; source '$REPO_ROOT/lib/scenario_run.sh'; source '$REPO_ROOT/lib/scenario_cheaper.sh'; NAMESPACE=kpg; GATEWAY_LOCAL_PORT=$GW_PORT; MODEL_NAME=sim-model; $1"
}

@test "scn_page_lines prints every sample of one metric, sorted" {
  lib "scn_page_lines kinference_policy_rule_matches_total 'kinference_policy_rule_matches_total{rule=\"standard\"} 2
kinference_policy_rule_matches_total{rule=\"small-requests\"} 1
# HELP x
kinference_picks_total{outcome=\"ok\"} 9'"
  assert_status 0 || return 1
  assert_eq 'kinference_policy_rule_matches_total{rule="small-requests"} 1
kinference_policy_rule_matches_total{rule="standard"} 2' "$output"
}

@test "the cheaper-model library defines no latency-budget pieces" {
  lib "declare -F | awk '{print \$3}' | grep -iE 'budget|invariant|candidate_predictions|observed_prediction|kinference_deployment' || echo none"
  assert_status 0 || return 1
  assert_eq none "$output" || return 1
  lib "compgen -v | grep -E 'BUDGET|TIE_MS|SCN_KINFERENCE_DEPLOYMENT' || echo none"
  assert_eq none "$output"
}

@test "the cheaper-model size policy's pinned spec hash is the hash of the shipped spec fixture" {
  local size
  size="$(bash -c "source '$REPO_ROOT/lib/common.sh'; source '$REPO_ROOT/lib/scenario_cheaper.sh'; printf '%s' \"\$SCN_CHEAP_SIZE_SPEC_SHA256\"")" || return 1
  assert_eq "$size" "$(jq -cS . "$SIZE_FIXTURE" | shasum -a 256 | cut -d' ' -f1)"
}

@test "the shipped spec fixture is the spec of the size policy file as kubectl reads it" {
  local k parsed
  k="$(command -v kubectl)" || { echo "kubectl is needed to read the cheaper-model policy" >&2; return 1; }
  parsed="$("$k" annotate --local -f "$DEMO_SRC/policies/cheaper-model-size.yaml" -o json kinference-playground-parse- | jq -cS '.spec')" || return 1
  assert_eq "$(jq -cS . "$SIZE_FIXTURE")" "$parsed"
}

@test "the size policy is named as the plan fixes it" {
  assert_eq cheaper-model-size "$(awk '/^metadata:/ { m = 1 } m && /^  name:/ { print $2; exit }' "$DEMO_SRC/policies/cheaper-model-size.yaml")"
}

@test "the size policy bounds inputTokens under 100 and maxTokens under 50, in one match entry" {
  assert_eq '[{"inputTokens":{"lessThan":100},"maxTokens":{"lessThan":50},"tenant":"cheap-app"}]' \
    "$(jq -cS '.rules[0].matches' "$SIZE_FIXTURE")" || return 1
  assert_eq '{"names":["sim-model-small"]}' "$(jq -c '.rules[0].route.consider[0].models' "$SIZE_FIXTURE")" || return 1
  assert_eq '{"fromRequest":true}' "$(jq -c '.rules[1].route.consider[0].models' "$SIZE_FIXTURE")"
}

@test "the small-a additions follow the additions rules" {
  local t="$DEMO_SRC/additions/10-small.yaml.tmpl"
  assert_file "$t" || return 1
  [ "$(ls "$DEMO_SRC/additions")" = 10-small.yaml.tmpl ] || return 1
  [ "$(grep -c 'namespace: \${NAMESPACE}' "$t")" -eq 3 ] || return 1
  grep -qF 'app.kubernetes.io/component: model-server-copy' "$t" || return 1
  grep -qF -- '--model=sim-model-small' "$t" || return 1
  grep -qF -- '--enable-sleep-mode' "$t" || return 1
  grep -qF 'VLLM_SERVER_DEV_MODE' "$t" || return 1
  grep -qF -- '- {name: sim-model-small}' "$t" || return 1
  # The pod template carries the name label the scenarios select pods by.
  [ "$(awk '/^kind: Deployment/ { d = 1 } d && /template:/ { t = 1 } t && /app.kubernetes.io\/name: small-a/ { print "yes"; exit }' "$t")" = yes ] || return 1
  grep -qF 'source "$(pg_base_dir)/pins.env"' "$DEMO_SRC/Justfile"
}
