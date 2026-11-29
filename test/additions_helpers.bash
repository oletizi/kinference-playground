# Shared setup for the additions tests: lib/additions.sh and install_all run
# against the stateful kubectl stub in test/stubs/additions (a small cluster
# kept in STUB_STATE), with the helm, curl and sha256sum fixture stubs behind
# it. The demos are the fixture demos in test/fixtures/additions.
load install_helpers

FIXDEMOS="$REPO_ROOT/test/fixtures/additions"
ALIASES="$FIXDEMOS/model-aliases"
CHEAPER="$FIXDEMOS/cheaper-model"
IWS=inferenceworkersets.kinference.buoyant.io

setup() {
  own_setup
  setup_install
  export STUB_STATE="$WORK/cluster.json"
  echo '{"objects": {}, "linger": {}}' > "$STUB_STATE"
  # Kinference's pool CRD is installed (the stub does not store CRDs).
  reply kubectl "get crd inferencepools.kinference.buoyant.io --ignore-not-found -o name" \
    customresourcedefinition.apiextensions.k8s.io/inferencepools.kinference.buoyant.io
}

# add <shell>: run with the stateful stub first on PATH and lib/install.sh
# (which loads lib/additions.sh) and lib/scenario_run.sh loaded.
add() {
  run env PATH="$REPO_ROOT/test/stubs/additions:$REPO_ROOT/test/stubs:/usr/bin:/bin" ADDITIONS_POLL_SECONDS=0 bash -c \
    "source '$REPO_ROOT/lib/common.sh'; source '$REPO_ROOT/lib/install.sh'; source '$REPO_ROOT/lib/scenario_run.sh'; NAMESPACE=kpg; SIM_IMAGE=example.invalid/sim:1; $1"
}

# put_object <key> <object-json>: store an object in the stub cluster.
put_object() {
  jq -c --arg k "$1" --argjson o "$2" '.objects[$k] = $o' "$STUB_STATE" > "$STUB_STATE.tmp" &&
    mv "$STUB_STATE.tmp" "$STUB_STATE"
}

# record_cm <entries> [owners]: the ownership ConfigMap in the stub cluster.
record_cm() {
  put_object configmaps/kpg/kinference-playground-owned "$(jq -nc --arg e "$1"$'\n' --arg o "${2:-}" '
    {apiVersion: "v1", kind: "ConfigMap",
     metadata: {name: "kinference-playground-owned", namespace: "kpg",
       labels: {"app.kubernetes.io/managed-by": "kinference-playground"}},
     data: ({entries: $e} + (if $o == "" then {} else {owners: ($o + "\n")} end))}')"
}

# pool_with <destination-json>...: the pool with these destinations.
pool_with() {
  put_object inferencepools.kinference.buoyant.io/kpg/inference-pool "$(printf '%s\n' "$@" | jq -sc '
    {apiVersion: "kinference.buoyant.io/v1alpha1", kind: "InferencePool",
     metadata: {name: "inference-pool", namespace: "kpg", generation: 2}, spec: {destinations: .}}')"
}

BASE_DESTS=('{"kind":"InferenceWorkerSet","name":"copy-a"}' '{"kind":"InferenceWorkerSet","name":"copy-b"}'
  '{"kind":"InferenceProvider","name":"provider-standin","namespace":"kpg-provider"}')

# base_cluster: what the base install leaves, recorded without an owner tag.
base_cluster() {
  local c
  rm -f "$STUB_FIXTURES/kubectl/get crd -o json.1"
  for c in copy-a copy-b; do
    put_object "$IWS/kpg/$c" "{\"apiVersion\":\"kinference.buoyant.io/v1alpha1\",\"kind\":\"InferenceWorkerSet\",\"metadata\":{\"name\":\"$c\",\"namespace\":\"kpg\"}}"
    put_object "deployments.apps/kpg/$c" "{\"apiVersion\":\"apps/v1\",\"kind\":\"Deployment\",\"metadata\":{\"name\":\"$c\",\"namespace\":\"kpg\"}}"
  done
  pool_with "${BASE_DESTS[@]}"
  record_cm "$(printf '%s\n' namespace/kpg namespace/kpg-provider deployments.apps/kpg/copy-a deployments.apps/kpg/copy-b \
    "$IWS/kpg/copy-a" "$IWS/kpg/copy-b" inferencepools.kinference.buoyant.io/kpg/inference-pool)"
}

# dests: the pool's destinations, one "<kind>/<name>" per line, in order.
dests() {
  jq -r '.objects["inferencepools.kinference.buoyant.io/kpg/inference-pool"].spec.destinations[] | "\(.kind)/\(.name)"' "$STUB_STATE"
}

# entries / owners: the ownership record's entries, and its "<entry> <owner>" lines.
entries() { jq -r '.objects["configmaps/kpg/kinference-playground-owned"].data.entries' "$STUB_STATE" | grep -v '^$'; }
owners() { jq -r '.objects["configmaps/kpg/kinference-playground-owned"].data.owners // ""' "$STUB_STATE" | grep -v '^$' || true; }

# live <key>: fail unless the stub cluster holds the object; dead <key>: unless it does not.
live() {
  jq -e --arg k "$1" '.objects[$k] != null' "$STUB_STATE" > /dev/null && return 0
  echo "expected $1 in the cluster" >&2; return 1
}
dead() {
  jq -e --arg k "$1" '.objects[$k] == null' "$STUB_STATE" > /dev/null && return 0
  echo "expected $1 not to be in the cluster" >&2; return 1
}

# no_changes: fail if any call could have changed the cluster (a client-side
# dry-run apply, which only reports the objects, is allowed).
no_changes() { refute_log ' (apply -f|apply --server-side|patch|delete|create|label|annotate|install|upgrade|uninstall)( |$)'; }

# has_line <line> <text>: fail unless <text> has <line> exactly.
has_line() {
  grep -Fxq -- "$1" <<<"$2" && return 0
  printf 'expected the line: %s\nin:\n%s\n' "$1" "$2" >&2; return 1
}
lacks_line() {
  grep -Fxq -- "$1" <<<"$2" || return 0
  printf 'did not expect the line: %s\nin:\n%s\n' "$1" "$2" >&2; return 1
}

POOL_KEY=inferencepools.kinference.buoyant.io/kpg/inference-pool

# stale <key> <n>: the next <n> JSON reads of the object report its
# conditions at the generation before its current one.
stale() {
  jq -c --arg k "$1" --argjson n "$2" '.stale[$k] = $n' "$STUB_STATE" > "$STUB_STATE.tmp" &&
    mv "$STUB_STATE.tmp" "$STUB_STATE"
}

# json_reads <res> <name>: how many times the object was read as JSON.
json_reads() { grep -c -- "get $1 $2 -n kpg --ignore-not-found -o json" "$STUB_CALL_LOG" || true; }
