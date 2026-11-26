load ownership_cleanup_helpers

# Cleanup and the objects controllers create at run time: custom resources
# owned by recorded ones, the gateway's leader Lease, and dependents that
# garbage collection removes after their owner is deleted.

# Every assertion stands on its own line: under bats only the last command of
# an && list, and no mid-test "! cmd", can fail a test (use refute_log).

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

@test "an owner whose CRD is already gone is not ok: refused, not a crash" {
  local bb=backendbindings.gateway.linkerd.io pool=inferencepools.kinference.buoyant.io
  record crd/$bb "$pool/kpg/inference-pool"
  crds_with_kinds "$bb:BackendBinding" "$pool:InferencePool"
  reply kubectl "get $bb -A -o json" "$(owned_binding pool-uid)"
  # No "get crd $pool" answer: the pool's CRD is gone, so reading the pool would fail.
  reply_rc kubectl "get $pool inference-pool -n kpg --ignore-not-found -o json" 1
  own 'own_cleanup ctx-a'
  assert_status 1
  assert_output_has "has custom resource $bb/kpg/inference-pool"
  assert_output_lacks "cannot read"
  refute_log 'delete|uninstall'
}

@test "a custom resource that appears after the early check stops the uninstall of its CRD chart" {
  record helmrelease/kpg/kinference-crds crd/$IPOL
  reply helm "list -n kpg -a -o json" '[{"name":"kinference-crds","namespace":"kpg"}]'
  reply kubectl "get crd -o json" "{\"items\":[{\"metadata\":{\"name\":\"$IPOL\",\"annotations\":{
    \"meta.helm.sh/release-name\":\"kinference-crds\",\"meta.helm.sh/release-namespace\":\"kpg\"}},
    \"spec\":{\"group\":\"kinference.buoyant.io\"}}]}"
  # The early check sees no InferencePolicy; the recheck before the uninstall
  # finds one the playground did not record.
  reply_nth 1 kubectl "get $IPOL -A -o json" '{"items":[]}'
  reply kubectl "get $IPOL -A -o json" '{"items":[{"metadata":{"name":"theirs","namespace":"team-a"}}]}'
  own 'own_cleanup ctx-a'
  assert_status 1
  assert_output_has "$IPOL/team-a/theirs"
  assert_output_has "before uninstalling Helm release kinference-crds"
  assert_output_has "record is kept"
  refute_log 'uninstall kinference-crds'
  refute_log 'delete crd'
}

@test "the recheck before an uninstall passes when the release's CRDs hold only recorded resources" {
  record_uids "$IPOL/kpg/mine mine-uid" helmrelease/kpg/kinference-crds crd/$IPOL "$IPOL/kpg/mine"
  reply helm "list -n kpg -a -o json" '[{"name":"kinference-crds","namespace":"kpg"}]'
  reply kubectl "get crd -o json" "{\"items\":[{\"metadata\":{\"name\":\"$IPOL\",\"annotations\":{
    \"meta.helm.sh/release-name\":\"kinference-crds\",\"meta.helm.sh/release-namespace\":\"kpg\"}},
    \"spec\":{\"group\":\"kinference.buoyant.io\"}}]}"
  reply kubectl "get $IPOL -A -o json" '{"items":[{"metadata":{"name":"mine","namespace":"kpg","uid":"mine-uid"}}]}'
  own 'own_cleanup ctx-a'
  assert_status 0
  assert_log 'uninstall kinference-crds -n kpg'
}

@test "a CRD listing that fails before an uninstall stops cleanup (no uninstall)" {
  record helmrelease/kpg/kinference-crds
  reply helm "list -n kpg -a -o json" '[{"name":"kinference-crds","namespace":"kpg"}]'
  # Listing 1 (the early check) works; listing 2 (the recheck before the
  # uninstall) fails.
  reply_nth_rc 2 kubectl "get crd -o json" 1
  own 'own_cleanup ctx-a'
  assert_status 1
  assert_output_has "cannot list CRDs"
  refute_log 'uninstall'
}

@test "a CRD listing that is not a list before an uninstall stops cleanup (no uninstall)" {
  record helmrelease/kpg/kinference-crds
  reply helm "list -n kpg -a -o json" '[{"name":"kinference-crds","namespace":"kpg"}]'
  reply_nth 2 kubectl "get crd -o json" 'not json'
  own 'own_cleanup ctx-a'
  assert_status 1
  assert_output_has "did not return a CRD list"
  refute_log 'uninstall'
}
