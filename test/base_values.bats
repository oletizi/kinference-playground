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
