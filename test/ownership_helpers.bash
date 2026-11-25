# Shared setup for the ownership tests: kubectl and helm stubs answer from
# fixtures written by the helpers below; every call lands in STUB_CALL_LOG.
load helpers

MANAGED='"app.kubernetes.io/managed-by":"kinference-playground"'
MUTATING='apply|create|install|upgrade|delete|patch|label|annotate'

setup() {
  WORK="$(mktemp -d)"
  export STUB_CALL_LOG="$WORK/calls.log" STUB_FIXTURES="$WORK/fixtures"
  : > "$STUB_CALL_LOG"
  mkdir -p "$STUB_FIXTURES/kubectl" "$STUB_FIXTURES/helm"
  crds
}

teardown() { rm -rf "$WORK"; }

# reply <tool> <argv-without-context> <body>: the stub prints <body> for that call.
reply() {
  local key="$2"
  printf '%s\n' "$3" > "$STUB_FIXTURES/$1/${key//\//%}"
}

# reply_nth <n> <tool> <argv-without-context> <body>: the n-th such call gets <body>.
reply_nth() {
  local key="$3"
  printf '%s\n' "$4" > "$STUB_FIXTURES/$2/${key//\//%}.$1"
}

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

# refute_log <regex>: fail if any logged call matches. A plain "! grep" does
# not fail a bats test unless it is the last line, so use this instead.
refute_log() {
  if grep -E -- "$1" "$STUB_CALL_LOG"; then
    echo "unexpected call(s) matching: $1" >&2
    return 1
  fi
}

no_mutating_calls() { refute_log "$MUTATING"; }
