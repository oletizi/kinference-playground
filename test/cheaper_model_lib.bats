load cheaper_model_helpers

# lib/scenario_budget.sh's pure pieces: per-candidate predictions from two
# Kinference metrics pages, the budget invariant, the step's setup and its
# verdict, and the observation event reader. Every assertion stands on its
# own line and uses a failing helper (see test/helpers.bash).

# lib <shell>: run with lib/scenario.sh, lib/findings.sh, lib/scenario_run.sh
# and lib/scenario_budget.sh loaded.
lib() {
  run env PATH="$REPO_ROOT/test/stubs/fixed:$REPO_ROOT/test/stubs/scenario:$REPO_ROOT/test/stubs:/usr/bin:/bin" bash -c \
    "source '$REPO_ROOT/lib/common.sh'; source '$REPO_ROOT/lib/policy.sh'; source '$REPO_ROOT/lib/scenario.sh'; source '$REPO_ROOT/lib/findings.sh'; source '$REPO_ROOT/lib/scenario_run.sh'; source '$REPO_ROOT/lib/scenario_budget.sh'; NAMESPACE=kpg; GATEWAY_LOCAL_PORT=$GW_PORT; MODEL_NAME=sim-model; $1"
}

# pages: Kinference's metrics before and after one decision, as files
# before.txt and after.txt (kpage's layout; see the helpers).
pages() {
  local f="$STUB_FIXTURES/curl/GET 127.0.0.1:49001%metrics"
  kpage 1
  cp "$f.1" "$WORK/before.txt"
  PK=21 CA=11 SA=4407.742 CB=11 SB=4407.742 CS=6 SS=2400
  kpage 2
  cp "$f.2" "$WORK/after.txt"
}

@test "candidate predictions are each worker's sum change over an isolated window" {
  pages
  lib "scn_candidate_predictions \"\$(cat '$WORK/before.txt')\" \"\$(cat '$WORK/after.txt')\" copy-a=$IP_A copy-b=$IP_B small-a=$IP_S"
  assert_status 0 || return 1
  assert_eq "copy-a=407.742
copy-b=407.742
small-a=400" "$output"
}

@test "candidate predictions match the worker by its exact pod IP, not a stale series" {
  pages
  lib "scn_candidate_predictions \"\$(cat '$WORK/before.txt')\" \"\$(cat '$WORK/after.txt')\" small-a=$IP_STALE"
  assert_status 0 || return 1
  assert_eq "not isolated: small-a (worker=\"$IP_STALE:8000\"): kinference_predicted_ttft_ms_count rose by 0, not 1" "$output"
}

@test "candidate predictions with two picks in the window report the window as not isolated" {
  pages
  PK=22
  kpage 2
  cp "$STUB_FIXTURES/curl/GET 127.0.0.1:49001%metrics.2" "$WORK/after.txt"
  lib "scn_candidate_predictions \"\$(cat '$WORK/before.txt')\" \"\$(cat '$WORK/after.txt')\" copy-a=$IP_A copy-b=$IP_B small-a=$IP_S"
  assert_status 0 || return 1
  assert_eq "not isolated: kinference_picks_total rose by 2, not 1" "$output"
}

@test "candidate predictions with a candidate never scored report the window as not isolated" {
  pages
  lib "scn_candidate_predictions \"\$(cat '$WORK/before.txt')\" \"\$(cat '$WORK/after.txt')\" copy-a=$IP_A other=10.244.0.99"
  assert_status 0 || return 1
  assert_eq "not isolated: other (worker=\"10.244.0.99:8000\"): no kinference_predicted_ttft_ms_count series after the decision" "$output"
}

@test "candidate predictions count a series new in the window from 0" {
  pages
  grep -v "worker=\"$IP_S:8000\"" "$WORK/before.txt" > "$WORK/b2.txt"
  lib "scn_candidate_predictions \"\$(cat '$WORK/b2.txt')\" \"\$(cat '$WORK/after.txt')\" small-a=$IP_S"
  assert_status 0 || return 1
  assert_eq "not isolated: small-a (worker=\"$IP_S:8000\"): kinference_predicted_ttft_ms_count rose by 6, not 1" "$output"
}

@test "candidate predictions refuse a worker that is not name=ip" {
  pages
  lib "scn_candidate_predictions \"\$(cat '$WORK/before.txt')\" \"\$(cat '$WORK/after.txt')\" copy-a"
  assert_status 1 || return 1
  assert_output_has "usage: scn_candidate_predictions <before-page> <after-page> <name>=<pod-ip>..." || return 1
}

@test "invariant reports a tie within the tolerance" {
  lib "scn_invariant_verdict chosen=copy-b 404 1 copy-a=401.5 copy-b=401.9 small-a=406"
  assert_status 0 || return 1
  assert_eq "tie: copy-b (401.9 ms) and copy-a (401.5 ms) are within 1 ms" "$output"
}

@test "invariant fails when the chosen candidate is over budget" {
  lib "scn_invariant_verdict chosen=copy-a 404 0 copy-a=407.742 copy-b=401.742 small-a=406"
  assert_status 0 || return 1
  assert_eq "fail: copy-a was over budget (407.742 ms > 404 ms)" "$output"
}

@test "invariant is inconclusive for a chosen worker that was not a candidate, or a malformed outcome" {
  lib "scn_invariant_verdict chosen=provider 404 0 copy-a=407.742 small-a=400"
  assert_status 0 || return 1
  assert_eq "inconclusive: the chosen worker provider is not among the candidates" "$output" || return 1
  lib "scn_invariant_verdict served 404 0 copy-a=407.742"
  assert_status 0 || return 1
  assert_eq "inconclusive: the outcome must be chosen=<worker> or refused, not served" "$output" || return 1
  lib "scn_invariant_verdict refused 404 0 copy-a=fast"
  assert_status 0 || return 1
  assert_eq "inconclusive: candidate copy-a=fast is not <worker>=<ms>" "$output"
}

@test "setup is met only when exactly the wanted candidate is within budget" {
  lib "scn_budget_setup small-a 404 copy-a=407.742 copy-b=407.742 small-a=400"
  assert_eq met "$output" || return 1
  lib "scn_budget_setup small-a 404 copy-a=401.742 copy-b=407.742 small-a=400"
  assert_eq unmet "$output" || return 1
  lib "scn_budget_setup none 404 copy-a=407.742 copy-b=407.742 small-a=406"
  assert_eq met "$output" || return 1
  lib "scn_budget_setup none 404 copy-a=407.742 copy-b=404 small-a=406"
  assert_eq unmet "$output"
}

@test "the budget verdict: a change is inconclusive, a broken invariant fails, an unmet setup is inconclusive" {
  lib "scn_budget_verdict changed fail fail met"
  assert_eq inconclusive "$output" || return 1
  lib "scn_budget_verdict settled pass fail met"
  assert_eq fail "$output" || return 1
  lib "scn_budget_verdict settled pass inconclusive met"
  assert_eq inconclusive "$output" || return 1
  lib "scn_budget_verdict settled fail inconclusive unknown"
  assert_eq fail "$output" || return 1
  lib "scn_budget_verdict settled pass pass unmet"
  assert_eq inconclusive "$output" || return 1
  lib "scn_budget_verdict settled pass tie met"
  assert_eq pass "$output" || return 1
  lib "scn_budget_verdict settled pass pass met"
  assert_eq pass "$output" || return 1
  lib "scn_budget_verdict settled inconclusive pass met"
  assert_eq inconclusive "$output"
}

@test "the observation event reader finds the request's own event in Kinference's log" {
  kinference_log '{"message":"tokenize failed; picking on load alone","workerset":"kpg/small-a"}' \
    "$(obs_event "$RID-other" 401.742 kpg/copy-a)" "$(obs_event "$RID-budget-1" 400.0 kpg/small-a)"
  lib "_SCN_CTX=ctx-a; scn_observed_prediction $RID-budget-1 $NOW"
  assert_status 0 || return 1
  assert_eq "predicted_ms 400, workerset kpg/small-a" "$output" || return 1
  lib "_SCN_CTX=ctx-a; scn_observed_prediction $RID-budget-9 $NOW"
  assert_status 0 || return 1
  assert_eq "none found" "$output"
}

@test "the cheaper-model policies' pinned spec hashes are the hashes of the shipped spec fixtures" {
  local size budget
  size="$(bash -c "source '$REPO_ROOT/lib/common.sh'; source '$REPO_ROOT/lib/scenario_budget.sh'; printf '%s' \"\$SCN_CHEAP_SIZE_SPEC_SHA256\"")" || return 1
  budget="$(bash -c "source '$REPO_ROOT/lib/common.sh'; source '$REPO_ROOT/lib/scenario_budget.sh'; printf '%s' \"\$SCN_CHEAP_BUDGET_SPEC_SHA256\"")" || return 1
  assert_eq "$size" "$(jq -cS . "$SIZE_FIXTURE" | shasum -a 256 | cut -d' ' -f1)" || return 1
  assert_eq "$budget" "$(jq -cS . "$BUDGET_FIXTURE" | shasum -a 256 | cut -d' ' -f1)"
}

@test "the shipped spec fixtures are the specs of the two policy files as kubectl reads them" {
  local k p parsed
  k="$(command -v kubectl)" || { echo "kubectl is needed to read the cheaper-model policies" >&2; return 1; }
  for p in size budget; do
    parsed="$("$k" annotate --local -f "$DEMO_SRC/policies/cheaper-model-$p.yaml" -o json kinference-playground-parse- | jq -cS '.spec')" || return 1
    assert_eq "$(jq -cS . "$REPO_ROOT/test/fixtures/cheaper-model-$p-policy.spec.json")" "$parsed" || return 1
  done
}

@test "the policies are named as the plan fixes them" {
  assert_eq cheaper-model-size "$(awk '/^metadata:/ { m = 1 } m && /^  name:/ { print $2; exit }' "$DEMO_SRC/policies/cheaper-model-size.yaml")" || return 1
  assert_eq cheaper-model-budget "$(awk '/^metadata:/ { m = 1 } m && /^  name:/ { print $2; exit }' "$DEMO_SRC/policies/cheaper-model-budget.yaml")"
}

@test "the size policy bounds inputTokens under 100 and maxTokens under 50, in one match entry" {
  assert_eq '[{"inputTokens":{"lessThan":100},"maxTokens":{"lessThan":50},"tenant":"cheap-app"}]' \
    "$(jq -cS '.rules[0].matches' "$SIZE_FIXTURE")" || return 1
  assert_eq '{"names":["sim-model-small"]}' "$(jq -c '.rules[0].route.consider[0].models' "$SIZE_FIXTURE")" || return 1
  assert_eq '{"fromRequest":true}' "$(jq -c '.rules[1].route.consider[0].models' "$SIZE_FIXTURE")"
}

@test "the budget policy writes its budget as a duration, the scenario's 404 ms, and rejects when none is left" {
  local ms
  ms="$(bash -c "source '$REPO_ROOT/lib/common.sh'; source '$REPO_ROOT/lib/scenario_budget.sh'; printf '%s' \"\$SCN_CHEAP_BUDGET_MS\"")" || return 1
  assert_eq string "$(jq -r '.rules[0].route.exclude[0].drop.predictedTTFT.greaterThan | type' "$BUDGET_FIXTURE")" || return 1
  assert_eq "${ms}ms" "$(jq -r '.rules[0].route.exclude[0].drop.predictedTTFT.greaterThan' "$BUDGET_FIXTURE")" || return 1
  assert_eq Reject "$(jq -r '.rules[0].route.onEmpty' "$BUDGET_FIXTURE")" || return 1
  assert_eq '["sim-model","sim-model-small"]' "$(jq -c '.rules[0].route.consider[0].models.names' "$BUDGET_FIXTURE")"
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

@test "a failed read of Kinference's log stops the run naming the Deployment" {
  reply_rc kubectl "logs -n kpg deploy/kinference --since-time=$NOW" 1
  lib "_SCN_CTX=ctx-a; scn_observed_prediction $RID-budget-1 $NOW; echo not-reached"
  assert_status 1 || return 1
  assert_output_has "cannot read Kinference's log (deploy/kinference in namespace kpg, since $NOW, context ctx-a)" || return 1
  assert_output_lacks "not-reached" || return 1
  assert_output_lacks "none found"
}

@test "the Kinference Deployment check dies naming the Deployment and namespace when it is missing" {
  reply kubectl "get deployments.apps kinference -n kpg --ignore-not-found -o name" ""
  lib "scn_require_kinference_deployment ctx-a; echo not-reached"
  assert_status 1 || return 1
  assert_output_has "Kinference's Deployment kinference is not in namespace kpg" || return 1
  assert_output_lacks "not-reached" || return 1
  reply kubectl "get deployments.apps kinference -n kpg --ignore-not-found -o name" "deployment.apps/kinference"
  lib "scn_require_kinference_deployment ctx-a; echo reached"
  assert_status 0 || return 1
  assert_output_has "reached"
}
