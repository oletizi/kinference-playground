# Shared setup for the policy and status tests: lib/policy.sh and
# lib/status.sh run against the kubectl and kinfctl stubs in test/stubs, in a
# scratch demo directory that links the real policies and has the kinfctl
# stub at .state/bin/kinfctl.
load ownership_helpers

POLICY_RES=inferencepolicies.kinference.buoyant.io
POOL_RES=inferencepools.kinference.buoyant.io
IWS_RES=inferenceworkersets.kinference.buoyant.io
LISTING=policies/listing-1.yaml
PARSE_KEY="annotate --local -f $LISTING -o json kinference-playground-parse-"

setup_policy() {
  DEMO="$WORK/demo"
  mkdir -p "$DEMO/.state/bin" "$STUB_FIXTURES/kinfctl"
  ln -s "$REPO_ROOT/demos/routing-policy/policies" "$DEMO/policies"
  printf '#!/usr/bin/env bash\nexec "%s" "$@"\n' "$REPO_ROOT/test/stubs/kinfctl" > "$DEMO/.state/bin/kinfctl"
  chmod +x "$DEMO/.state/bin/kinfctl"
  export INSTALL_DEMO_DIR="$DEMO" STUB_SHA256=bbbb POLICY_POLL_SECONDS=0
  POOL_OBJECTS="$DEMO/.state/pool-objects.yaml"
}

# pol <shell>: run from the demo directory with the stubs first on PATH and
# the policy and status libraries loaded.
pol() {
  run env PATH="$REPO_ROOT/test/stubs:/usr/bin:/bin" bash -c \
    "cd '$DEMO'; source '$REPO_ROOT/lib/common.sh'; source '$REPO_ROOT/lib/policy.sh'; source '$REPO_ROOT/lib/status.sh'; NAMESPACE=kpg; PROVIDER=existing; $1"
}

# parses_as <file> <kind> <name>: kubectl reads <file> as one object.
parses_as() {
  reply kubectl "annotate --local -f $1 -o json kinference-playground-parse-" \
    "$(jq -n --arg k "$2" --arg n "$3" '{kind: $k, metadata: {name: $n}}')"
}

# checked <policy>...: kinfctl's -o json lists these policies as checked.
checked_json() {
  local p out="[]"
  for p in "$@"; do out="$(jq -c --arg p "$p" '. + [{policy: $p, errors: [], warnings: []}]' <<<"$out")"; done
  jq -n --argjson ps "$out" '{ok: true, policies: $ps}'
}

# policy_obj <name> <generation> <observed> <accepted>: the live InferencePolicy.
policy_obj() {
  reply kubectl "get $POLICY_RES $1 -n kpg -o json" "$(jq -n --arg n "$1" --argjson g "$2" \
    --argjson o "$3" --arg a "$4" '{metadata: {name: $n, generation: $g},
      spec: {rules: [{name: "r"}]},
      status: {state: "InForce", conditions: [{type: "Accepted", status: $a, observedGeneration: $o}]}}')"
}

# pool_ref <name>: the pool's spec.policyRef names <name>.
pool_ref() {
  reply kubectl "get $POOL_RES inference-pool -n kpg -o json" "$(jq -n --arg n "$1" '{metadata: {name: "inference-pool"},
    spec: {policyRef: {group: "kinference.buoyant.io", kind: "InferencePolicy", name: $n}},
    status: {conditions: [{type: "Accepted", status: "True"}, {type: "ResolvedRefs", status: "True"}]}}')"
}

# applied <name>: the playground last applied policy <name>.
applied() { printf '%s\n' "$1" > "$DEMO/.state/applied-policy"; }
