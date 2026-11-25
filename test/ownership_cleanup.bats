load ownership_helpers

# Every assertion stands on its own line: under bats only the last command of
# an && list, and no mid-test "! cmd", can fail a test (use refute_log).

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

@test "cleanup deletes in order: other objects, releases, CRDs, namespaces" {
  record namespace/kpg crd/$IPOL helmrelease/kpg/kinference deployments.apps/kpg/sim "$IPOL/kpg/p1"
  empty_namespace kpg
  helm_in_kpg
  crd_present "$IPOL" '[{"metadata":{"name":"p1","namespace":"kpg"}}]'
  own 'own_cleanup ctx-a'
  [ "$status" -eq 0 ]
  local rel obj cr ns crd
  rel="$(line_of '^helm --kube-context ctx-a uninstall kinference -n kpg')"
  obj="$(line_of '^kubectl --context ctx-a delete deployments.apps sim -n kpg')"
  cr="$(line_of "^kubectl --context ctx-a delete $IPOL p1 -n kpg")"
  crd="$(line_of "^kubectl --context ctx-a delete crd $IPOL")"
  ns="$(line_of '^kubectl --context ctx-a delete namespace kpg')"
  # Custom resources go while their controller still runs (no stuck
  # finalizers), before the CRD chart's uninstall can remove their type.
  [ "$cr" -lt "$rel" ]
  [ "$obj" -lt "$rel" ]
  # Newest first: the custom resource was recorded after the Deployment.
  [ "$cr" -lt "$obj" ]
  [ "$rel" -lt "$crd" ]
  [ "$crd" -lt "$ns" ]
}

@test "cleanup uninstalls releases newest first and waits for dependents" {
  record namespace/kpg helmrelease/kpg/kinference-crds helmrelease/kpg/kinference deployments.apps/kpg/sim
  empty_namespace kpg
  reply helm "list -n kpg -a -o json" '[{"name":"kinference-crds","namespace":"kpg"},{"name":"kinference","namespace":"kpg"}]'
  own 'own_cleanup ctx-a'
  [ "$status" -eq 0 ]
  local ctl crdchart
  ctl="$(line_of 'uninstall kinference -n kpg')"
  crdchart="$(line_of 'uninstall kinference-crds -n kpg')"
  [ "$ctl" -lt "$crdchart" ]
  assert_log 'delete deployments.apps sim -n kpg --ignore-not-found --wait=true --cascade=foreground'
}

@test "cleanup skips a recorded custom resource whose CRD is already gone" {
  record namespace/kpg "$IPOL/kpg/p1" deployments.apps/kpg/sim
  empty_namespace kpg
  own 'own_cleanup ctx-a'
  [ "$status" -eq 0 ]
  refute_log "delete $IPOL"
  assert_log 'delete deployments.apps sim -n kpg'
}

@test "cleanup accepts a custom resource owned by a recorded custom resource" {
  local bb=backendbindings.gateway.linkerd.io pool=inferencepools.kinference.buoyant.io
  record crd/$bb "$pool/kpg/inference-pool"
  crds_with_kinds "$bb:BackendBinding" "$pool:InferencePool"
  reply kubectl "get crd $bb --ignore-not-found -o name" "customresourcedefinition.apiextensions.k8s.io/$bb"
  reply kubectl "get crd $pool --ignore-not-found -o name" "customresourcedefinition.apiextensions.k8s.io/$pool"
  reply kubectl "get $pool -A -o json" '{"items":[{"metadata":{"name":"inference-pool","namespace":"kpg"}}]}'
  reply kubectl "get $bb -A -o json" "$(owned_binding pool-uid)"
  reply kubectl "get $pool inference-pool -n kpg --ignore-not-found -o json" '{"metadata":{"uid":"pool-uid"}}'
  own 'own_cleanup ctx-a'
  [ "$status" -eq 0 ]
  assert_log "delete crd $bb"
}

@test "cleanup refuses a custom resource whose owner is recorded but has another uid" {
  local bb=backendbindings.gateway.linkerd.io pool=inferencepools.kinference.buoyant.io
  record crd/$bb "$pool/kpg/inference-pool"
  crds_with_kinds "$bb:BackendBinding" "$pool:InferencePool"
  reply kubectl "get $bb -A -o json" "$(owned_binding someone-elses-uid)"
  reply kubectl "get $pool inference-pool -n kpg --ignore-not-found -o json" '{"metadata":{"uid":"pool-uid"}}'
  own 'own_cleanup ctx-a'
  [ "$status" -ne 0 ]
  assert_output_has "$bb/kpg/inference-pool"
  refute_log 'delete|uninstall'
}

@test "cleanup refuses a custom resource whose owner the playground did not record" {
  local bb=backendbindings.gateway.linkerd.io pool=inferencepools.kinference.buoyant.io
  record crd/$bb
  crds_with_kinds "$bb:BackendBinding" "$pool:InferencePool"
  reply kubectl "get $bb -A -o json" "$(owned_binding pool-uid)"
  reply kubectl "get $pool inference-pool -n kpg --ignore-not-found -o json" '{"metadata":{"uid":"pool-uid"}}'
  own 'own_cleanup ctx-a'
  [ "$status" -ne 0 ]
  assert_output_has "$bb/kpg/inference-pool"
  refute_log 'delete|uninstall'
}

@test "a late recheck waits, bounded, for garbage collection to remove dependents" {
  record namespace/kpg deployments.apps/kpg/sim
  empty_namespace kpg
  # Listing 2 (first recheck) still shows the deleted Deployment's ReplicaSet;
  # listing 3 shows it gone.
  reply_nth 2 kubectl "get replicasets.apps -n kpg -o json" \
    '{"items":[{"metadata":{"name":"sim-1","uid":"rs1","ownerReferences":[{"uid":"gone"}]}}]}'
  run env OWN_GC_WAIT_SECONDS=30 PATH="$REPO_ROOT/test/stubs:/usr/bin:/bin" bash -c \
    "source '$REPO_ROOT/lib/common.sh'; source '$REPO_ROOT/lib/ownership.sh'; NAMESPACE=kpg; own_cleanup ctx-a"
  [ "$status" -eq 0 ]
  line_of 'delete namespace kpg'
}

@test "the gateway controller's leader Lease is allowed only with the gateway release recorded" {
  record namespace/kpg helmrelease/kpg/gateway
  empty_namespace kpg
  reply helm "list -n kpg -a -o json" '[{"name":"gateway","namespace":"kpg"}]'
  TYPES+=(leases.coordination.k8s.io)
  empty_namespace kpg
  objects kpg leases.coordination.k8s.io '[{"metadata":{"name":"gateway-cp-leader","uid":"l1"}}]'
  own 'own_cleanup ctx-a'
  [ "$status" -eq 0 ]
  line_of 'delete namespace kpg'
}

@test "a Lease of another name, or without the gateway release, is refused" {
  record namespace/kpg helmrelease/kpg/kinference
  helm_in_kpg
  TYPES+=(leases.coordination.k8s.io)
  empty_namespace kpg
  objects kpg leases.coordination.k8s.io '[{"metadata":{"name":"gateway-cp-leader","uid":"l1"}},
    {"metadata":{"name":"readers-leader","uid":"l2"}}]'
  own 'own_cleanup ctx-a'
  [ "$status" -ne 0 ]
  assert_output_has "leases.coordination.k8s.io/gateway-cp-leader"
  assert_output_has "leases.coordination.k8s.io/readers-leader"
  refute_log 'delete|uninstall'
}

@test "cleanup deletes the namespace holding the record last" {
  record namespace/kpg namespace/kpg-extra
  empty_namespace kpg
  empty_namespace kpg-extra
  own 'own_cleanup ctx-a'
  [ "$status" -eq 0 ]
  local extra own_ns
  extra="$(line_of 'delete namespace kpg-extra')"
  own_ns="$(line_of 'delete namespace kpg ')"
  [ "$extra" -lt "$own_ns" ]
}

@test "cleanup refuses a namespace holding an unlabelled Deployment and deletes nothing" {
  record namespace/kpg helmrelease/kpg/kinference
  empty_namespace kpg
  helm_in_kpg
  objects kpg deployments.apps '[{"metadata":{"name":"readers-app","uid":"u1"}}]'
  own 'own_cleanup ctx-a'
  [ "$status" -ne 0 ]
  assert_output_has "namespace/kpg"
  assert_output_has "deployments.apps/readers-app"
  assert_output_has "Nothing was deleted"
  refute_log 'delete|uninstall'
}

@test "cleanup honours the namespace exception list" {
  record namespace/kpg helmrelease/kpg/kinference
  empty_namespace kpg
  helm_in_kpg
  objects kpg serviceaccounts '[{"metadata":{"name":"default","uid":"sa"}}]'
  objects kpg configmaps "[{\"metadata\":{\"name\":\"kube-root-ca.crt\",\"uid\":\"ca\"}},
    {\"metadata\":{\"name\":\"kinference-playground-owned\",\"uid\":\"rec\",\"labels\":{$MANAGED}}}]"
  objects kpg secrets '[{"metadata":{"name":"sh.helm.release.v1.kinference.v1","uid":"hs",
    "labels":{"owner":"helm","name":"kinference"}},"type":"helm.sh/release.v1"}]'
  objects kpg deployments.apps "[{\"metadata\":{\"name\":\"kinference\",\"uid\":\"d1\",\"annotations\":{$HELM_ANN}}}]"
  objects kpg replicasets.apps '[{"metadata":{"name":"kinference-1","uid":"rs1","ownerReferences":[{"uid":"d1"}]}}]'
  objects kpg pods '[{"metadata":{"name":"kinference-1-a","uid":"p1","ownerReferences":[{"uid":"rs1"}]}}]'
  objects kpg events '[{"metadata":{"name":"kinference.1","uid":"e1"}}]'
  objects kpg services "[{\"metadata\":{\"name\":\"kinference\",\"uid\":\"s1\",\"annotations\":{$HELM_ANN}}}]"
  objects kpg endpoints '[{"metadata":{"name":"kinference","uid":"ep1"}}]'
  own 'own_cleanup ctx-a'
  [ "$status" -eq 0 ]
  line_of 'delete namespace kpg'
}

@test "cleanup refuses objects of an unrecorded Helm release and endpoints of a foreign Service" {
  record namespace/kpg helmrelease/kpg/kinference
  empty_namespace kpg
  objects kpg deployments.apps '[{"metadata":{"name":"other","uid":"d9",
    "annotations":{"meta.helm.sh/release-name":"other","meta.helm.sh/release-namespace":"kpg"}}}]'
  objects kpg pods '[{"metadata":{"name":"stray","uid":"p9","ownerReferences":[{"uid":"d9"}]}}]'
  objects kpg services '[{"metadata":{"name":"readers-svc","uid":"s9"}}]'
  objects kpg endpoints '[{"metadata":{"name":"readers-svc","uid":"ep9"}}]'
  own 'own_cleanup ctx-a'
  [ "$status" -ne 0 ]
  assert_output_has "deployments.apps/other"
  assert_output_has "pods/stray"
  assert_output_has "services/readers-svc"
  assert_output_has "endpoints/readers-svc"
  refute_log 'delete|uninstall'
}

@test "cleanup refuses to delete a CRD that has an unrecorded custom resource" {
  record crd/$IPOL "$IPOL/kpg/mine"
  crd_present "$IPOL" '[{"metadata":{"name":"mine","namespace":"kpg"}},
    {"metadata":{"name":"theirs","namespace":"team-a"}}]'
  own 'own_cleanup ctx-a'
  [ "$status" -ne 0 ]
  assert_output_has "crd/$IPOL"
  assert_output_has "$IPOL/team-a/theirs"
  refute_log 'delete|uninstall'
}

@test "cleanup checks unrecorded CRDs in the inventory groups before any helm uninstall" {
  record helmrelease/kpg/kinference-crds
  reply helm "list -n kpg -a -o json" '[{"name":"kinference-crds","namespace":"kpg"}]'
  crd_present "$IPOL" '[{"metadata":{"name":"theirs","namespace":"team-a"}}]'
  own 'own_cleanup ctx-a'
  [ "$status" -ne 0 ]
  assert_output_has "$IPOL/team-a/theirs"
  refute_log 'delete|uninstall'
}

@test "cleanup leaves unrecorded inventory CRDs whose resources are all the playground's" {
  record helmrelease/kpg/kinference
  helm_in_kpg
  crd_present "$IPOL" "[{\"metadata\":{\"name\":\"from-chart\",\"namespace\":\"kpg\",\"annotations\":{$HELM_ANN}}}]"
  own 'own_cleanup ctx-a'
  [ "$status" -eq 0 ]
  line_of 'uninstall kinference'
  refute_log 'delete crd'
}

@test "cleanup allows custom resources of a recorded Helm release" {
  record crd/$IPOL helmrelease/kpg/kinference
  helm_in_kpg
  crd_present "$IPOL" "[{\"metadata\":{\"name\":\"from-chart\",\"namespace\":\"kpg\",\"annotations\":{$HELM_ANN}}}]"
  own 'own_cleanup ctx-a'
  [ "$status" -eq 0 ]
  line_of "delete crd $IPOL"
}

@test "cleanup rechecks a namespace just before deleting it" {
  record namespace/kpg deployments.apps/kpg/sim
  empty_namespace kpg
  reply_nth 2 kubectl "get deployments.apps -n kpg -o json" '{"items":[{"metadata":{"name":"late","uid":"l1"}}]}'
  own 'own_cleanup ctx-a'
  [ "$status" -ne 0 ]
  assert_output_has "deployments.apps/late"
  assert_output_has "record is kept"
  line_of 'delete deployments.apps sim'
  refute_log 'delete namespace'
}

@test "a rerun after a late refusal finishes the cleanup" {
  record namespace/kpg helmrelease/kpg/kinference
  empty_namespace kpg
  helm_in_kpg
  # The second listing (the recheck before the namespace delete) finds a
  # reader's Deployment; the reader moves it away before the rerun.
  reply_nth 2 kubectl "get deployments.apps -n kpg -o json" '{"items":[{"metadata":{"name":"late","uid":"l1"}}]}'
  # On the rerun the release is already gone.
  reply_nth 2 helm "list -n kpg -a -o json" '[]'
  own 'own_cleanup ctx-a'
  [ "$status" -ne 0 ]
  assert_output_has "deployments.apps/late"
  assert_output_has "record is kept"
  line_of 'uninstall kinference'
  refute_log 'delete namespace'
  own 'own_cleanup ctx-a'
  [ "$status" -eq 0 ]
  [ "$(grep -c 'uninstall' "$STUB_CALL_LOG")" -eq 1 ]
  line_of 'delete namespace kpg'
}

@test "cleanup rechecks a CRD just before deleting it" {
  record crd/$IPOL namespace/kpg
  empty_namespace kpg
  crd_present "$IPOL"
  reply_nth 2 kubectl "get $IPOL -A -o json" '{"items":[{"metadata":{"name":"late","namespace":"team-a"}}]}'
  own 'own_cleanup ctx-a'
  [ "$status" -ne 0 ]
  assert_output_has "$IPOL/team-a/late"
  assert_output_has "record is kept"
  refute_log 'delete crd'
  refute_log 'delete namespace'
}

@test "cleanup lists every refusal" {
  record namespace/kpg crd/$IPOL
  empty_namespace kpg
  objects kpg configmaps '[{"metadata":{"name":"readers-config","uid":"c1"}}]'
  crd_present "$IPOL" '[{"metadata":{"name":"theirs","namespace":"team-a"}}]'
  own 'own_cleanup ctx-a'
  [ "$status" -ne 0 ]
  assert_output_has "configmaps/readers-config"
  assert_output_has "$IPOL/team-a/theirs"
  assert_output_has "2 refusal"
}

@test "cleanup fails closed when a CRD's custom resources cannot be listed" {
  record crd/$IPOL
  crd_present "$IPOL"
  reply kubectl "get $IPOL -A -o json" ''
  own 'own_cleanup ctx-a'
  [ "$status" -ne 0 ]
  assert_output_has "did not return a list"
  refute_log 'delete|uninstall'
}

@test "cleanup skips recorded items that are already gone" {
  record crd/$IPOL helmrelease/kpg/kinference
  reply helm "list -n kpg -a -o json" '[]'
  own 'own_cleanup ctx-a'
  [ "$status" -eq 0 ]
  refute_log 'uninstall|delete crd'
}

@test "cleanup with no record deletes nothing and succeeds" {
  own 'own_cleanup ctx-a'
  [ "$status" -eq 0 ]
  assert_output_has "nothing"
  refute_log 'delete|uninstall'
}
