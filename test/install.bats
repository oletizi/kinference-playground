load install_helpers

# Every assertion stands on its own line and uses a failing helper (see
# test/helpers.bash): under bash 3.2 a mid-test [[ ]] cannot fail a test.

setup() {
  own_setup
  setup_install
}

@test "install stops on a conflict before changing anything" {
  releases kinference:default:kinference-0.1.0-alpha.8
  inst 'install_all ctx-a'
  assert_status 1
  assert_output_has "helmrelease/default/kinference"
  no_mutating_calls
  assert_eq "" "$(cat "$STUB_CURL_LOG")"
}

@test "preflight runs before any apply or install" {
  inst 'install_all ctx-a'
  assert_status 0
  local pre_helm pre_crd first
  pre_helm="$(grep -n -E '^helm .* list -A -a -o json' "$STUB_CALL_LOG" | head -1 | cut -d: -f1)"
  pre_crd="$(grep -n -E '^kubectl .* get crd -o json' "$STUB_CALL_LOG" | head -1 | cut -d: -f1)"
  first="$(grep -n -E "$MUTATING" "$STUB_CALL_LOG" | head -1 | cut -d: -f1)"
  [ -n "$pre_helm" ]
  [ -n "$pre_crd" ]
  [ -n "$first" ]
  [ "$pre_helm" -lt "$first" ]
  [ "$pre_crd" -lt "$first" ]
}

@test "a ready wait that runs out dies naming the resource" {
  pool_status 1 1 Accepted:False ResolvedRefs:True
  inst 'INSTALL_WAIT_SECONDS=0 ADDITIONS_POLL_SECONDS=0 install_all ctx-a'
  assert_status 1
  assert_output_has "$POOL/inference-pool in namespace kpg did not report Accepted at its current generation within 0s"
  assert_output_lacks "installed: Kinference"
}

@test "a re-applied pool whose conditions are True at an older generation does not satisfy the install's wait" {
  pool_status 4 3 Accepted:True ResolvedRefs:True
  inst 'INSTALL_WAIT_SECONDS=0 ADDITIONS_POLL_SECONDS=0 install_all ctx-a'
  assert_status 1
  assert_output_has "$POOL/inference-pool in namespace kpg did not report Accepted at its current generation"
  assert_output_has "Accepted is True at observedGeneration 3, but the pool is at generation 4"
  assert_output_lacks "installed: Kinference"
}

@test "a re-applied pool whose conditions reach the current generation satisfies the install's wait" {
  pool_status nth 1 4 3 Accepted:True ResolvedRefs:True
  pool_status 4 4 Accepted:True ResolvedRefs:True
  inst 'ADDITIONS_POLL_SECONDS=0 install_all ctx-a'
  assert_status 0
  assert_output_has "$POOL/inference-pool: Accepted (generation 4)"
  assert_output_has "$POOL/inference-pool: ResolvedRefs (generation 4)"
  # One stale read, then current for Accepted, then ResolvedRefs.
  assert_eq 3 "$(grep -c -- "$POOL_JSON" "$STUB_CALL_LOG")"
}

@test "a worker set Ready at an older generation does not satisfy the install's wait" {
  iws_status copy-b 2 1 Ready:True
  inst 'INSTALL_WAIT_SECONDS=0 ADDITIONS_POLL_SECONDS=0 install_all ctx-a'
  assert_status 1
  assert_output_has "inferenceworkersets.kinference.buoyant.io/copy-b in namespace kpg did not report Ready at its current generation"
  assert_output_has "Ready is True at observedGeneration 1, but the worker set is at generation 2"
}

@test "a rollout that does not finish dies naming the deployment" {
  reply_rc kubectl "rollout status deployment/provider-standin -n kpg-provider --timeout=300s" 1
  inst 'install_all ctx-a'
  assert_status 1
  assert_output_has "deployment/provider-standin in namespace kpg-provider was not ready within 300s"
}

@test "install waits for the simulators, gateway, worker sets, provider and pool" {
  inst 'install_all ctx-a'
  assert_status 0
  assert_log 'rollout status deployment/copy-a -n kpg '
  assert_log 'rollout status deployment/copy-b -n kpg '
  assert_log 'rollout status deployment/kinference-gw-gatewayd -n kpg '
  assert_log 'wait --for=condition=Programmed gateways.gateway.networking.k8s.io/kinference-gw -n kpg'
  # The worker sets and the pool: read after the apply, each condition at
  # the object's current generation (not kubectl wait alone).
  assert_log 'get inferenceworkersets.kinference.buoyant.io copy-a -n kpg --ignore-not-found -o json'
  assert_log 'get inferenceworkersets.kinference.buoyant.io copy-b -n kpg --ignore-not-found -o json'
  assert_log 'wait --for=condition=Ready inferenceproviders.kinference.buoyant.io/provider-standin -n kpg-provider'
  assert_log "$POOL_JSON"
  assert_output_has "$POOL/inference-pool: ResolvedRefs (generation 1)"
  refute_log "wait --for=condition=.* (inferenceworkersets|$POOL)"
}

@test "install records every object it creates" {
  inst 'install_all ctx-a'
  assert_status 0
  assert_recorded namespace/kpg namespace/kpg-provider \
    crd/httproutes.gateway.networking.k8s.io \
    validatingadmissionpolicies.admissionregistration.k8s.io/safe-upgrades.gateway.networking.k8s.io \
    validatingadmissionpolicybindings.admissionregistration.k8s.io/safe-upgrades.gateway.networking.k8s.io \
    helmrelease/kpg/gateway-crds helmrelease/kpg/gateway helmrelease/kpg/kinference-crds helmrelease/kpg/kinference \
    crd/gatewaybackends.gateway.linkerd.io crd/backendbindings.gateway.linkerd.io \
    crd/inferencepools.kinference.buoyant.io \
    services/kpg/kinference-gw-gatewayd gateways.gateway.networking.k8s.io/kpg/kinference-gw \
    httproutes.gateway.networking.k8s.io/kpg/kinference-route \
    services/kpg/copy-a deployments.apps/kpg/copy-a services/kpg/copy-b deployments.apps/kpg/copy-b \
    services/kpg-provider/provider-standin deployments.apps/kpg-provider/provider-standin \
    gatewaybackends.gateway.linkerd.io/kpg-provider/provider-standin \
    inferenceproviders.kinference.buoyant.io/kpg-provider/provider-standin \
    referencegrants.gateway.networking.k8s.io/kpg-provider/allow-pool-to-provider \
    inferenceworkersets.kinference.buoyant.io/kpg/copy-a inferenceworkersets.kinference.buoyant.io/kpg/copy-b \
    "$POOL/kpg/inference-pool"
}

@test "install fills every placeholder from the pins and the config" {
  inst 'install_all ctx-a'
  assert_status 0
  output="$(cat "$STUB_CALL_LOG.stdin")"
  assert_output_lacks '${'
  assert_output_has "--model=test-model"
  assert_output_has "--zmq-topic=kv@\$(POD_IP):5557@test-model"
  assert_output_has "image: example.invalid/sim:1@sha256:$GOOD_SHA"
  assert_output_has "namespace: kpg-provider"
  assert_output_has "{kind: InferenceProvider, name: provider-standin, namespace: kpg-provider}"
  assert_output_has "{group: kinference.buoyant.io, kind: InferencePool, namespace: kpg}"
  assert_output_has "- {name: test-model}"
}

@test "Helm releases go into NAMESPACE at the pinned versions, with the values file" {
  inst 'install_all ctx-a'
  assert_status 0
  assert_log '^helm --kube-context ctx-a upgrade --install gateway-crds oci://example.invalid/gw/gateway-crds -n kpg --version 8.8.8-g '
  assert_log '^helm --kube-context ctx-a upgrade --install gateway oci://example.invalid/gw/gateway -n kpg --version 8.8.8-g '
  assert_log '^helm --kube-context ctx-a upgrade --install kinference-crds oci://example.invalid/kin/kinference-crds -n kpg --version 9.9.9-k '
  assert_log "^helm --kube-context ctx-a upgrade --install kinference oci://example.invalid/kin/kinference -n kpg --version 9.9.9-k .* -f $DEMO/values/kinference.yaml --wait"
}

@test "a rerun leaves releases the playground deployed with the same chart and values alone" {
  local c ver sha
  reply helm "list -n kpg -a -o json" \
    '[{"name":"gateway-crds"},{"name":"gateway"},{"name":"kinference-crds"},{"name":"kinference"}]'
  for c in gateway-crds gateway kinference-crds kinference; do
    case "$c" in gateway*) ver=8.8.8-g ;; *) ver=9.9.9-k ;; esac
    sha=none
    [ "$c" = kinference ] && sha="$GOOD_SHA"
    reply helm "history $c -n kpg --max 1 -o json" \
      "[{\"status\":\"deployed\",\"chart\":\"$c-$ver\",\"description\":\"kinference-playground $c-$ver values-sha256 $sha\"}]"
  done
  inst 'install_all ctx-a'
  assert_status 0
  refute_log ' upgrade '
  assert_output_has "Helm release kinference (kinference-9.9.9-k) is already installed; unchanged"
}

@test "Gateway API CRDs already applied unchanged are not applied again, but stay recorded" {
  reply_rc kubectl "$GWAPI_DIFF" 0
  inst 'install_all ctx-a'
  assert_status 0
  refute_log 'apply --server-side --field-manager=kinference-playground -f -'
  assert_log 'apply --server-side --field-manager=kinference-playground --dry-run=server -f - -o name'
  assert_recorded crd/httproutes.gateway.networking.k8s.io \
    validatingadmissionpolicies.admissionregistration.k8s.io/safe-upgrades.gateway.networking.k8s.io
}

@test "a failing Gateway API diff stops the install" {
  reply_rc kubectl "$GWAPI_DIFF" 2
  inst 'install_all ctx-a'
  assert_status 1
  assert_output_has "kubectl diff of the Gateway API standard-install.yaml failed"
  refute_log 'server-side --field-manager=kinference-playground (--dry-run=server )?-f - -o name'
}

@test "a CRD list that cannot be read after a chart install stops the install, with the release recorded" {
  # Listing 5 is the one right after the gateway-crds install (1: preflight;
  # 2-4: recording the two namespaces and the Gateway API objects).
  reply_nth 5 kubectl "get crd -o json" 'not json'
  inst 'install_all ctx-a'
  assert_status 1
  assert_output_has "cannot record the CRDs of release gateway-crds"
  assert_recorded helmrelease/kpg/gateway-crds
  refute_log 'upgrade --install gateway oci'
}

@test "a release with other values is upgraded" {
  reply helm "list -n kpg -a -o json" '[{"name":"kinference"}]'
  reply helm "history kinference -n kpg --max 1 -o json" \
    '[{"status":"deployed","chart":"kinference-9.9.9-k","description":"kinference-playground kinference-9.9.9-k values-sha256 older"}]'
  inst 'install_all ctx-a'
  assert_status 0
  assert_log 'upgrade --install kinference '
  assert_output_has "upgrading Helm release kinference to kinference-9.9.9-k: its last revision is not the playground's (status deployed, chart kinference-9.9.9-k, description \"kinference-playground kinference-9.9.9-k values-sha256 older\")"
}

@test "a Gateway API download with the wrong checksum stops before applying it" {
  export STUB_SHA256=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
  inst 'install_all ctx-a'
  assert_status 1
  assert_output_has "checksum mismatch"
  refute_log 'server-side'
  refute_file "$DEMO/.state/gateway-api/standard-install-v7.7.7.yaml"
}

@test "an apply that fails part way records what it created, then dies" {
  reply_nth 4 kubectl "$APPLY" service/copy-a
  reply_nth_rc 4 kubectl "$APPLY" 1
  inst 'install_all ctx-a'
  assert_status 1
  assert_output_has "kubectl apply of simulator copy-a failed"
  assert_recorded services/kpg/copy-a
  refute_log 'rollout'
}

@test "install leaves the pool's policyRef to policy-apply" {
  # policy-apply sets spec.policyRef with its own field manager. Install
  # applies the pool client-side from a manifest without policyRef, and a
  # client-side apply leaves alone a field that neither its last applied
  # configuration nor the new manifest has, so a rerun keeps the policy
  # attached. Only the Gateway API CRDs are applied server-side.
  inst 'install_all ctx-a'
  assert_status 0
  assert_eq 1 "$(grep -c 'kind: InferencePool$' "$STUB_CALL_LOG.stdin")"
  assert_eq 0 "$(grep -c 'policyRef' "$STUB_CALL_LOG.stdin")"
  assert_eq 1 "$(grep -c -E '^kubectl .* apply --server-side --field-manager=kinference-playground -f - ' "$STUB_CALL_LOG")"
}

@test "install leaves the caller's traps alone" {
  inst 'trap "echo caller-trap" EXIT; install_all ctx-a; trap -p EXIT'
  assert_status 0
  assert_output_has "echo caller-trap"
}

@test "uninstall_all deletes only what the record lists" {
  record namespace/kpg services/kpg/copy-a
  TYPES=(services)
  reply kubectl "api-resources --namespaced --verbs=list -o name" services
  reply kubectl "get services -n kpg -o json" '{"items":[]}'
  mkdir -p "$DEMO/.state"; echo sensitive-local > "$DEMO/.state/applied-policy"
  inst 'uninstall_all ctx-a'
  assert_status 0
  refute_file "$DEMO/.state/applied-policy"
  assert_log 'delete services copy-a -n kpg'
  assert_log 'delete namespace kpg'
  refute_log 'uninstall|delete crd'
}
