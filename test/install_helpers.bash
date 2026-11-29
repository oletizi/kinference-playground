# Shared setup for the install tests: install_all runs against the kubectl,
# helm, curl and sha256sum stubs in test/stubs, in a scratch demo directory
# that links the real manifests and values and has its own pins.
load ownership_helpers

GOOD_SHA=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
POOL=inferencepools.kinference.buoyant.io
APPLY='apply -f - -o name'
SSA='apply --server-side --field-manager=kinference-playground -f - -o name'
SSA_DRY='apply --server-side --field-manager=kinference-playground --dry-run=server -f - -o name'
GWAPI_DIFF='diff --server-side --field-manager=kinference-playground -f -'

setup_install() {
  DEMO="$WORK/demo"
  mkdir -p "$DEMO"
  ln -s "$REPO_ROOT/base/manifests" "$DEMO/manifests"
  ln -s "$REPO_ROOT/base/values" "$DEMO/values"
  cat > "$DEMO/pins.env" <<EOF
KINFERENCE_VERSION=9.9.9-k
KINFERENCE_CHART_REPO=oci://example.invalid/kin
GATEWAY_CHART_VERSION=8.8.8-g
GATEWAY_CHART_REPO=oci://example.invalid/gw
GWAPI_VERSION=7.7.7
GWAPI_STANDARD_INSTALL_SHA256=$GOOD_SHA
SIM_IMAGE='example.invalid/sim:1@sha256:$GOOD_SHA'
MODEL_NAME=test-model
EOF
  export INSTALL_DEMO_DIR="$DEMO" STUB_SHA256="$GOOD_SHA" STUB_CURL_LOG="$WORK/curl.log"
  export STUB_CURL_BINARY_BODY="standard-install" STUB_CURL_SHA256_BODY=unused
  : > "$STUB_CURL_LOG"
  releases
  reply helm "list -n kpg -a -o json" '[]'
  # The preflight sees no CRDs; later listings (after the installs) see them all.
  cluster_crds
  reply_nth 1 kubectl "get crd -o json" '{"items":[]}'
  applies
  ready_objects
}

# status_obj <generation> <observed> <condition>:<status>...: an object at
# <generation> whose conditions were observed at <observed>.
status_obj() {
  local g="$1" o="$2"
  shift 2
  printf '%s\n' "$@" | jq -R 'split(":") | {type: .[0], status: .[1]}' |
    jq -sc --argjson g "$g" --argjson o "$o" '{metadata: {generation: $g},
      status: {conditions: map(. + {observedGeneration: $o})}}'
}

# pool_status / iws_status <copy> [n] <generation> <observed> <condition:status>...:
# what the install's generation-checked reads of the pool and a worker set
# see (the n-th read with n given).
POOL_JSON="get inferencepools.kinference.buoyant.io inference-pool -n kpg --ignore-not-found -o json"
pool_status() {
  if [ "$#" -gt 0 ] && [ "$1" = nth ]; then
    local n="$2"; shift 2
    reply_nth "$n" kubectl "$POOL_JSON" "$(status_obj "$@")"
  else
    reply kubectl "$POOL_JSON" "$(status_obj "$@")"
  fi
}
iws_status() {
  local c="$1"
  shift
  reply kubectl "get inferenceworkersets.kinference.buoyant.io $c -n kpg --ignore-not-found -o json" "$(status_obj "$@")"
}

# ready_objects: the worker sets and the pool report their conditions at
# their current generation.
ready_objects() {
  iws_status copy-a 1 1 Ready:True
  iws_status copy-b 1 1 Ready:True
  pool_status 1 1 Accepted:True ResolvedRefs:True
}

# cluster_crds: the CRDs after install, with kinds, scopes and Helm owners.
cluster_crds() {
  local out="[]" c n kind rel
  for c in httproutes.gateway.networking.k8s.io:HTTPRoute: gateways.gateway.networking.k8s.io:Gateway: \
    referencegrants.gateway.networking.k8s.io:ReferenceGrant: \
    gatewaybackends.gateway.linkerd.io:GatewayBackend:gateway-crds \
    backendbindings.gateway.linkerd.io:BackendBinding:gateway-crds \
    inferenceworkersets.kinference.buoyant.io:InferenceWorkerSet:kinference-crds \
    inferencepools.kinference.buoyant.io:InferencePool:kinference-crds \
    inferenceproviders.kinference.buoyant.io:InferenceProvider:kinference-crds; do
    IFS=: read -r n kind rel <<<"$c"
    out="$(jq -c --arg n "$n" --arg k "$kind" --arg r "$rel" '. + [{
      metadata: {name: $n, annotations: (if $r == "" then {} else
        {"meta.helm.sh/release-name": $r, "meta.helm.sh/release-namespace": "kpg"} end)},
      spec: {group: ($n | sub("^[^.]*[.]"; "")), scope: "Namespaced", names: {kind: $k}}}]' <<<"$out")"
  done
  reply kubectl "get crd -o json" "{\"items\":$out}"
}

# applies: what kubectl apply -o name reports, call by call, in install order.
applies() {
  local gwapi
  gwapi="$(printf '%s\n' customresourcedefinition.apiextensions.k8s.io/httproutes.gateway.networking.k8s.io \
    validatingadmissionpolicy.admissionregistration.k8s.io/safe-upgrades.gateway.networking.k8s.io \
    validatingadmissionpolicybinding.admissionregistration.k8s.io/safe-upgrades.gateway.networking.k8s.io)"
  # kubectl diff finds changes (a first install) unless a test says otherwise.
  reply_rc kubectl "$GWAPI_DIFF" 1
  reply kubectl "$SSA" "$gwapi"
  reply kubectl "$SSA_DRY" "$gwapi"
  reply_nth 1 kubectl "$APPLY" namespace/kpg
  reply_nth 2 kubectl "$APPLY" namespace/kpg-provider
  reply_nth 3 kubectl "$APPLY" "$(printf '%s\n' service/kinference-gw-gatewayd \
    gateway.gateway.networking.k8s.io/kinference-gw httproute.gateway.networking.k8s.io/kinference-route)"
  reply_nth 4 kubectl "$APPLY" "$(printf '%s\n' service/copy-a deployment.apps/copy-a)"
  reply_nth 5 kubectl "$APPLY" "$(printf '%s\n' service/copy-b deployment.apps/copy-b)"
  reply_nth 6 kubectl "$APPLY" "$(printf '%s\n' service/provider-standin deployment.apps/provider-standin \
    gatewaybackend.gateway.linkerd.io/provider-standin \
    inferenceprovider.kinference.buoyant.io/provider-standin \
    referencegrant.gateway.networking.k8s.io/allow-pool-to-provider)"
  reply_nth 7 kubectl "$APPLY" "$(printf '%s\n' inferenceworkerset.kinference.buoyant.io/copy-a \
    inferenceworkerset.kinference.buoyant.io/copy-b inferencepool.kinference.buoyant.io/inference-pool)"
}

# inst <shell>: run with the stubs first on PATH and the install library loaded.
inst() {
  run env PATH="$REPO_ROOT/test/stubs:/usr/bin:/bin" bash -c \
    "source '$REPO_ROOT/lib/common.sh'; source '$REPO_ROOT/lib/install.sh'; NAMESPACE=kpg; $1"
}

# recorded: every entry written to the ownership record, one per line.
recorded() {
  grep -o '"entries": "[^"]*"' "$STUB_CALL_LOG.stdin" | cut -d'"' -f4 |
    awk '{ gsub(/\\n/, "\n"); printf "%s", $0 "\n" }' | grep -v '^$' | sort -u
}

# assert_recorded <entry>...: fail unless each entry was recorded.
assert_recorded() {
  local all e
  all="$(recorded)"
  for e in "$@"; do
    grep -Fxq -- "$e" <<<"$all" && continue
    printf 'expected %s to be recorded; recorded:\n%s\n' "$e" "$all" >&2
    return 1
  done
}
