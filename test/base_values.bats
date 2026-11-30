load helpers

# base/values/kinference.yaml is the chart values every demo shares.
# Kinference counts a tenant that is not in tenant_labels as "default", so
# every tenant a demo sends must be listed there.

BASE_VALUES="$REPO_ROOT/base/values/kinference.yaml"
TENANTS="research burst-app burst-restricted alias-app batch-jobs batch-interactive cheap-app"

# tenant_labels: the tenant_labels list in the base values, one per line.
tenant_labels() {
  grep -E '^ *tenant_labels: *\[' "$BASE_VALUES" | sed -n 's/^[^[]*\[\(.*\)\].*$/\1/p' | tr ',' '\n' | tr -d ' '
}

@test "the base values list every demo tenant in tenant_labels" {
  local labels t
  assert_file "$BASE_VALUES" || return 1
  labels="$(tenant_labels)"
  [ -n "$labels" ] || { echo "no tenant_labels: [...] line in $BASE_VALUES" >&2; return 1; }
  for t in $TENANTS; do
    grep -Fxq -- "$t" <<<"$labels" ||
      { printf 'tenant %s is not in tenant_labels; listed:\n%s\n' "$t" "$labels" >&2; return 1; }
  done
  assert_eq "$(printf '%s\n' $TENANTS)" "$labels" || return 1
}

# profile_block <name>: the lines of config.profiles.<name>, indentation kept.
profile_block() {
  awk -v n="$1" '
    /^config:/ { c = 1; next }
    /^[^ #]/ { c = 0; p = 0; b = 0 }
    c && /^  profiles:/ { p = 1; next }
    p && /^  [^ ]/ { p = 0 }
    p && $0 ~ "^    " n ":$" { b = 1; next }
    b && /^    [^ ]/ { b = 0 }
    b && !/^ *#/ { print }' "$BASE_VALUES"
}

@test "the base values add one routing profile, smaller-model, and leave the chart's default profile alone" {
  assert_eq "    smaller-model:" "$(awk '/^  profiles:/ { p = 1; next } p && /^  [^ ]/ { p = 0 } p && /^    [^ #]/' "$BASE_VALUES")" || return 1
  # The chart's default profile as shipped (KINFERENCE_VERSION in pins.env),
  # with base_ms and the per-token prefill coefficient halved.
  assert_eq "      predictor:
        base_ms: 200.0
        queue_ms_per_entry: 0.2
        attention_uncached_token_ms: 0.071875
        attention_uncached_per_every_token_ms: 0.0001171875
        cache_pressure_penalty_ms: 0.0
        q_running_penalty_peak_ms: 0
        forward_pass_ms: 5
        expected_overlap_alpha: 1.0
      picker:
        top_k_min: 1
        top_k_fraction: 0.0
        inflight_tracking: true
        replication_threshold_pct: 10
        replication_warm_target: 2
        tie_tolerance_ms: 0
      tokenize:
        mode: render" "$(profile_block smaller-model)"
}
