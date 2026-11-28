# Fixtures shared by the cleanup tests (ownership_cleanup*.bats).
load ownership_helpers
TYPES=(configmaps secrets serviceaccounts deployments.apps replicasets.apps pods events services endpoints)
IPOL=inferencepolicies.kinference.buoyant.io
HELM_ANN='"meta.helm.sh/release-name":"kinference","meta.helm.sh/release-namespace":"kpg"'
PRESENT_CRDS=()

# empty_namespace <ns>: api-resources lists TYPES and the namespace holds nothing.
empty_namespace() {
  local t
  reply kubectl "api-resources --namespaced --verbs=list -o name" "$(printf '%s\n' "${TYPES[@]}")"
  for t in "${TYPES[@]}"; do reply kubectl "get $t -n $1 -o json" '{"items":[]}'; done
}

# objects <ns> <type> <items-json>: the namespace holds these objects of <type>.
objects() { reply kubectl "get $2 -n $1 -o json" "{\"items\":$3}"; }

# crd_present <crd> [<items-json>]: the CRD exists (listed by get crd) with these
# custom resources.
crd_present() {
  PRESENT_CRDS+=("$1")
  crds "${PRESENT_CRDS[@]}"
  reply kubectl "get crd $1 --ignore-not-found -o name" "customresourcedefinition.apiextensions.k8s.io/$1"
  reply kubectl "get $1 -A -o json" "{\"items\":${2:-[]}}"
}

# crds_with_kinds <crd:Kind>...: the cluster's CRDs, with kinds, all namespaced,
# each with no custom resources until the test says otherwise.
crds_with_kinds() {
  local c out="[]" n
  for c in "$@"; do
    n="${c%%:*}"
    reply kubectl "get $n -A -o json" '{"items":[]}'
    out="$(jq -c --arg n "$n" --arg g "${n#*.}" --arg k "${c#*:}" \
      '. + [{metadata:{name:$n},spec:{group:$g,scope:"Namespaced",names:{kind:$k}}}]' <<<"$out")"
  done
  reply kubectl "get crd -o json" "{\"items\":$out}"
}

# owned_binding <owner-uid>: a BackendBinding list whose only item is
# controlled by InferencePool inference-pool with that uid.
owned_binding() {
  printf '{"items":[{"metadata":{"name":"inference-pool","namespace":"kpg","ownerReferences":[{"apiVersion":"kinference.buoyant.io/v1alpha1","kind":"InferencePool","name":"inference-pool","uid":"%s","controller":true}]}}]}' "$1"
}

helm_in_kpg() { reply helm "list -n kpg -a -o json" '[{"name":"kinference","namespace":"kpg"}]'; }

# line_of <regex>: line number of the first matching call; fails if none.
line_of() {
  local n
  n="$(grep -n -E -- "$1" "$STUB_CALL_LOG" | head -1 | cut -d: -f1)"
  [ -n "$n" ] || { echo "no call matching: $1" >&2; return 1; }
  echo "$n"
}
