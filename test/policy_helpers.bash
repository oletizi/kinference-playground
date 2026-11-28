# Shared setup for the policy and status tests: lib/policy.sh and
# lib/status.sh run against the kubectl and kinfctl stubs in test/stubs, in a
# scratch demo directory that links the real policies and has the kinfctl
# stub at .state/bin/kinfctl.
load ownership_helpers

POLICY_RES=inferencepolicies.kinference.buoyant.io
POOL_RES=inferencepools.kinference.buoyant.io
IWS_RES=inferenceworkersets.kinference.buoyant.io
LISTING=policies/example-policy.yaml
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

POLICY_GET_SUFFIX="-n kpg --ignore-not-found -o json"

# policy_obj <name> <generation> <observed> <accepted> [referenced-by]: the
# live InferencePolicy; referenced-by is a comma-separated list of pools
# (default inference-pool; "-" for none).
policy_obj() {
  local refs="${5:-inference-pool}"
  [ "$refs" != "-" ] || refs=""
  reply kubectl "get $POLICY_RES $1 $POLICY_GET_SUFFIX" "$(jq -n --arg n "$1" --argjson g "$2" \
    --argjson o "$3" --arg a "$4" --arg r "$refs" '{metadata: {name: $n, generation: $g},
      spec: {rules: [{name: "r"}]},
      status: {state: "InForce", referencedBy: ($r | split(",") | map(select(. != ""))),
        conditions: [{type: "Accepted", status: $a, observedGeneration: $o}]}}')"
}

# pool_ref <name> [group] [kind]: the pool's spec.policyRef names <name>
# ("-" for no policyRef), as read by policy_in_effect and by status.
pool_ref() {
  local body
  body="$(jq -n --arg n "$1" --arg g "${2:-kinference.buoyant.io}" --arg k "${3:-InferencePolicy}" \
    '{metadata: {name: "inference-pool"},
    spec: (if $n == "-" then {} else {policyRef: {group: $g, kind: $k, name: $n}} end),
    status: {conditions: [{type: "Accepted", status: "True"}, {type: "ResolvedRefs", status: "True"}]}}')"
  reply kubectl "get $POOL_RES inference-pool -n kpg -o json" "$body"
  reply kubectl "get $POOL_RES inference-pool -n kpg --ignore-not-found -o json" "$body"
}

# applied <name>: the playground last applied policy <name>.
applied() { printf '%s\n' "$1" > "$DEMO/.state/applied-policy"; }

ALONE="check -n kpg $LISTING"
ALONE_JSON="check -n kpg -o json $LISTING"
OBJS_GET="get $POOL_RES,$IWS_RES,inferenceproviders.kinference.buoyant.io,referencegrants.gateway.networking.k8s.io -A -o yaml"
POLICY_ENTRY="$POLICY_RES/kpg/sensitive-local"
# The pool install creates and records; policy-apply attaches only to it.
POOL_ENTRY="$POOL_RES/kpg/inference-pool"
LIVE_UID_GET="get $POLICY_RES sensitive-local -n kpg --ignore-not-found -o jsonpath={.metadata.uid}"
APPLY_KEY="apply -n kpg -f $LISTING -o json"
CREATE_KEY="create -n kpg -f $LISTING --save-config -o json"

with_pool() { printf 'check -n kpg --pool kpg/inference-pool %s %s' "$POOL_OBJECTS" "$*"; }

# check_passes: kinfctl passes the listing alone and with the pool.
check_passes() {
  parses_as "$LISTING" InferencePolicy sensitive-local
  reply kinfctl "$ALONE" "$LISTING: kpg/sensitive-local: ok"
  reply kinfctl "$ALONE_JSON" "$(checked_json kpg/sensitive-local)"
  reply kubectl "$OBJS_GET" "kind: List"
  reply kinfctl "$(with_pool "$LISTING")" "$LISTING: kpg/sensitive-local: ok"
  reply kinfctl "$(with_pool -o json "$LISTING")" "$(checked_json kpg/sensitive-local)"
}

# live_uid <uid>: InferencePolicy sensitive-local exists in kpg with this uid.
live_uid() { reply kubectl "$LIVE_UID_GET" "$1"; }

# applies_as <uid>: kubectl apply of the listing reports the object with this uid.
applies_as() { reply kubectl "$APPLY_KEY" "$(_policy_json "$1")"; }

# creates_as <uid>: kubectl create of the listing (no policy of that name yet)
# reports the new object with this uid.
creates_as() { reply kubectl "$CREATE_KEY" "$(_policy_json "$1")"; }

_policy_json() {
  jq -n --arg u "$1" '{kind: "InferencePolicy", metadata: {name: "sensitive-local", namespace: "kpg", uid: $u}}'
}

# no_mutating_calls_but_parse: nothing changed the cluster (the offline
# annotate --local parse is not a change).
no_mutating_calls_but_parse() {
  grep -v -e ' annotate --local ' "$STUB_CALL_LOG" > "$WORK/calls.cluster" || true
  if grep -E -- "$MUTATING" "$WORK/calls.cluster"; then
    echo "unexpected cluster change(s) above" >&2
    return 1
  fi
}

# in_effect: the applied policy is in effect on the pool at once.
in_effect() {
  policy_obj sensitive-local 1 1 True
  pool_ref sensitive-local
}
