# Shared setup for the ownership tests: kubectl and helm stubs answer from
# fixtures written by the helpers below; every call lands in STUB_CALL_LOG.
load helpers

MANAGED='"app.kubernetes.io/managed-by":"kinference-playground"'
# A mutating verb as its own argument (so a name like safe-upgrades.* does not match).
MUTATING=' (apply|create|install|upgrade|uninstall|delete|patch|label|annotate)( |$)'

setup() { own_setup; }

# own_setup: the stub log and fixtures in a fresh WORK directory.
own_setup() {
  WORK="$(mktemp -d)"
  export STUB_CALL_LOG="$WORK/calls.log" STUB_FIXTURES="$WORK/fixtures"
  # Late rechecks look once (no waiting for garbage collection) unless a test
  # sets these itself.
  export OWN_GC_WAIT_SECONDS=0 OWN_GC_POLL_SECONDS=0
  : > "$STUB_CALL_LOG"
  mkdir -p "$STUB_FIXTURES/kubectl" "$STUB_FIXTURES/helm"
  # Helm 3, so release listings carry -a (see own_helm_list).
  reply helm "version --template {{.Version}}" v3.15.0
  crds
}

teardown() { rm -rf "$WORK"; }

# own <shell>: run with the stubs first on PATH and the ownership library loaded.
own() {
  run env PATH="$REPO_ROOT/test/stubs:/usr/bin:/bin" bash -c \
    "source '$REPO_ROOT/lib/common.sh'; source '$REPO_ROOT/lib/ownership.sh'; NAMESPACE=kpg; $1"
}

# record <entry>...: the ownership ConfigMap in kpg holds these entries.
record() {
  local entries body
  entries="$(printf '%s\n' "$@")"
  body="$(jq -n --arg e "$entries" '{metadata: {name: "kinference-playground-owned",
    labels: {"app.kubernetes.io/managed-by": "kinference-playground"}}, data: {entries: $e}}')"
  reply kubectl "get configmap kinference-playground-owned -n kpg --ignore-not-found -o json" "$body"
}

# record_uids <uids> <entry>...: like record, and data.uids holds <uids>
# ("<entry> <uid>" lines: the uid the playground recorded for an object it created).
record_uids() {
  local uids="$1" entries body
  shift
  entries="$(printf '%s\n' "$@")"
  body="$(jq -n --arg e "$entries" --arg u "$uids" '{metadata: {name: "kinference-playground-owned",
    labels: {"app.kubernetes.io/managed-by": "kinference-playground"}}, data: {entries: $e, uids: $u}}')"
  reply kubectl "get configmap kinference-playground-owned -n kpg --ignore-not-found -o json" "$body"
}

# record_from_last_write: the ownership ConfigMap now reads back as the last
# one the code under test applied (kubectl apply -f -), so a test can chain calls.
record_from_last_write() {
  local body
  body="$(jq -s 'map(select(.kind == "ConfigMap" and .metadata.name == "kinference-playground-owned")) | last' \
    "$STUB_CALL_LOG.stdin")" || return 1
  [ "$body" != null ] || { echo "no ownership ConfigMap was written" >&2; return 1; }
  reply kubectl "get configmap kinference-playground-owned -n kpg --ignore-not-found -o json" "$body"
}

# releases <name:namespace:chart>...: what helm list -A reports.
releases() {
  local r out="[]" name ns chart
  for r in "$@"; do
    IFS=: read -r name ns chart <<<"$r"
    out="$(jq -c --arg n "$name" --arg s "$ns" --arg c "$chart" '. + [{name:$n,namespace:$s,chart:$c,status:"deployed"}]' <<<"$out")"
  done
  reply helm "list -A -a -o json" "$out"
}

# crds <name>...: the cluster's CRDs; the group is everything after the first dot.
crds() {
  local c out="[]"
  for c in "$@"; do
    out="$(jq -c --arg n "$c" --arg g "${c#*.}" '. + [{metadata:{name:$n},spec:{group:$g}}]' <<<"$out")"
  done
  reply kubectl "get crd -o json" "{\"items\":$out}"
}

ns_exists() { reply kubectl "get namespace $1 --ignore-not-found -o name" "namespace/$1"; }

no_mutating_calls() { refute_log "$MUTATING"; }
