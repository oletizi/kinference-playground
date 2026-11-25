load ownership_helpers

TYPES=(configmaps secrets serviceaccounts deployments.apps replicasets.apps pods events services endpoints)
IPOL=inferencepolicies.kinference.buoyant.io
HELM_ANN='"meta.helm.sh/release-name":"kinference","meta.helm.sh/release-namespace":"kpg"'

# empty_namespace <ns>: api-resources lists TYPES and the namespace holds nothing.
empty_namespace() {
  local t
  reply kubectl "api-resources --namespaced --verbs=list -o name" "$(printf '%s\n' "${TYPES[@]}")"
  for t in "${TYPES[@]}"; do reply kubectl "get $t -n $1 -o json" '{"items":[]}'; done
}

# objects <ns> <type> <items-json>: the namespace holds these objects of <type>.
objects() { reply kubectl "get $2 -n $1 -o json" "{\"items\":$3}"; }

# crd_present <crd> [<items-json>]: the CRD exists with these custom resources.
crd_present() {
  reply kubectl "get crd $1 --ignore-not-found -o name" "customresourcedefinition.apiextensions.k8s.io/$1"
  reply kubectl "get $1 -A -o json" "{\"items\":${2:-[]}}"
}

helm_in_kpg() { reply helm "list -n kpg -a -o json" '[{"name":"kinference","namespace":"kpg"}]'; }

line_of() { grep -n -E -- "$1" "$STUB_CALL_LOG" | head -1 | cut -d: -f1; }

@test "cleanup deletes in order: releases, other objects, namespaces, CRDs last" {
  record "$IPOL/kpg/p1" crd/$IPOL namespace/kpg deployments.apps/kpg/sim helmrelease/kpg/kinference
  empty_namespace kpg
  helm_in_kpg
  crd_present "$IPOL" '[{"metadata":{"name":"p1","namespace":"kpg"}}]'
  own 'own_cleanup ctx-a'
  [ "$status" -eq 0 ]
  local rel obj cr ns crd
  rel="$(line_of '^helm --kube-context ctx-a uninstall kinference -n kpg')"
  obj="$(line_of '^kubectl --context ctx-a delete deployments.apps sim -n kpg')"
  cr="$(line_of "^kubectl --context ctx-a delete $IPOL p1 -n kpg")"
  ns="$(line_of '^kubectl --context ctx-a delete namespace kpg')"
  crd="$(line_of "^kubectl --context ctx-a delete crd $IPOL")"
  [ -n "$rel" ] && [ -n "$obj" ] && [ -n "$cr" ] && [ -n "$ns" ] && [ -n "$crd" ]
  [ "$rel" -lt "$obj" ] && [ "$rel" -lt "$cr" ]
  [ "$obj" -lt "$ns" ] && [ "$cr" -lt "$ns" ]
  [ "$ns" -lt "$crd" ]
}

@test "cleanup refuses a namespace holding an unlabelled Deployment and deletes nothing" {
  record namespace/kpg helmrelease/kpg/kinference
  empty_namespace kpg
  helm_in_kpg
  objects kpg deployments.apps '[{"metadata":{"name":"readers-app","uid":"u1"}}]'
  own 'own_cleanup ctx-a'
  [ "$status" -ne 0 ]
  [[ "$output" == *"namespace/kpg"* ]]
  [[ "$output" == *"deployments.apps/readers-app"* ]]
  ! grep -E 'delete|uninstall' "$STUB_CALL_LOG"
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
  grep -q 'delete namespace kpg' "$STUB_CALL_LOG"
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
  [[ "$output" == *"deployments.apps/other"* ]]
  [[ "$output" == *"pods/stray"* ]]
  [[ "$output" == *"services/readers-svc"* ]]
  [[ "$output" == *"endpoints/readers-svc"* ]]
  ! grep -E 'delete|uninstall' "$STUB_CALL_LOG"
}

@test "cleanup refuses to delete a CRD that has an unrecorded custom resource" {
  record crd/$IPOL "$IPOL/kpg/mine"
  crd_present "$IPOL" '[{"metadata":{"name":"mine","namespace":"kpg"}},
    {"metadata":{"name":"theirs","namespace":"team-a"}}]'
  own 'own_cleanup ctx-a'
  [ "$status" -ne 0 ]
  [[ "$output" == *"crd/$IPOL"* ]]
  [[ "$output" == *"$IPOL/team-a/theirs"* ]]
  ! grep -E "delete crd" "$STUB_CALL_LOG"
  ! grep -E 'delete|uninstall' "$STUB_CALL_LOG"
}

@test "cleanup allows custom resources of a recorded Helm release" {
  record crd/$IPOL helmrelease/kpg/kinference
  helm_in_kpg
  crd_present "$IPOL" "[{\"metadata\":{\"name\":\"from-chart\",\"namespace\":\"kpg\",\"annotations\":{$HELM_ANN}}}]"
  own 'own_cleanup ctx-a'
  [ "$status" -eq 0 ]
  grep -q "delete crd $IPOL" "$STUB_CALL_LOG"
}

@test "cleanup lists every refusal" {
  record namespace/kpg crd/$IPOL
  empty_namespace kpg
  objects kpg configmaps '[{"metadata":{"name":"readers-config","uid":"c1"}}]'
  crd_present "$IPOL" '[{"metadata":{"name":"theirs","namespace":"team-a"}}]'
  own 'own_cleanup ctx-a'
  [ "$status" -ne 0 ]
  [[ "$output" == *"configmaps/readers-config"* ]]
  [[ "$output" == *"$IPOL/team-a/theirs"* ]]
  [[ "$output" == *"2 refusal"* ]]
}

@test "cleanup skips recorded items that are already gone" {
  record crd/$IPOL helmrelease/kpg/kinference
  reply helm "list -n kpg -a -o json" '[]'
  own 'own_cleanup ctx-a'
  [ "$status" -eq 0 ]
  ! grep -E 'uninstall|delete crd' "$STUB_CALL_LOG"
}

@test "cleanup with no record deletes nothing and succeeds" {
  own 'own_cleanup ctx-a'
  [ "$status" -eq 0 ]
  [[ "$output" == *"nothing"* ]]
  ! grep -E 'delete|uninstall' "$STUB_CALL_LOG"
}
