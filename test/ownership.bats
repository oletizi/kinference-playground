load ownership_helpers

# --- own_preflight ---------------------------------------------------------

@test "preflight passes on an empty cluster and issues only read calls" {
  releases; crds
  own 'own_preflight ctx-a kpg'
  [ "$status" -eq 0 ]
  no_mutating_calls
  grep -q -- '--context ctx-a' "$STUB_CALL_LOG"
  grep -q -- '--kube-context ctx-a' "$STUB_CALL_LOG"
}

@test "preflight ignores releases and CRDs outside the inventory" {
  releases redis:default:redis-19.0.1
  crds certificates.cert-manager.io
  own 'own_preflight ctx-a kpg'
  [ "$status" -eq 0 ]
}

@test "preflight dies on a foreign Kinference release and mutates nothing" {
  releases kinference:default:kinference-0.1.0-alpha.8
  crds
  own 'own_preflight ctx-a kpg'
  [ "$status" -eq 1 ]
  assert_output_has "helmrelease/default/kinference"
  no_mutating_calls
}

@test "preflight lists every conflict, not just the first" {
  ns_exists kpg
  releases kinference:default:kinference-0.1.0-alpha.8 gw:infra:gateway-crds-0.1.0-alpha.7
  crds inferencepolicies.kinference.buoyant.io httproutes.gateway.networking.k8s.io \
    gatewaybackends.gateway.linkerd.io
  own 'own_preflight ctx-a kpg'
  [ "$status" -eq 1 ]
  assert_output_has "namespace/kpg"
  assert_output_has "helmrelease/default/kinference"
  assert_output_has "helmrelease/infra/gw"
  assert_output_has "crd/inferencepolicies.kinference.buoyant.io"
  assert_output_has "crd/httproutes.gateway.networking.k8s.io"
  assert_output_has "crd/gatewaybackends.gateway.linkerd.io"
  assert_output_has "6 conflict"
  no_mutating_calls
}

@test "preflight treats an unrecorded provider stand-in namespace as a conflict" {
  ns_exists kpg-provider
  releases; crds
  own 'own_preflight ctx-a kpg'
  [ "$status" -eq 1 ]
  assert_output_has "namespace/kpg-provider"
  assert_output_has "1 conflict"
  no_mutating_calls
}

@test "preflight treats an unrecorded Gateway API admission policy or binding as a conflict" {
  local vap=validatingadmissionpolicies.admissionregistration.k8s.io/safe-upgrades.gateway.networking.k8s.io
  local vapb=validatingadmissionpolicybindings.admissionregistration.k8s.io/safe-upgrades.gateway.networking.k8s.io
  reply kubectl "get ${vap%%/*} ${vap#*/} --ignore-not-found -o name" "validatingadmissionpolicy/x"
  reply kubectl "get ${vapb%%/*} ${vapb#*/} --ignore-not-found -o name" "validatingadmissionpolicybinding/x"
  releases; crds
  own 'own_preflight ctx-a kpg'
  assert_status 1
  assert_output_has "$vap: exists"
  assert_output_has "$vapb: exists"
  no_mutating_calls
  record "$vap" "$vapb"
  own 'own_preflight ctx-a kpg'
  assert_status 0
}

@test "preflight passes when both playground namespaces are recorded" {
  ns_exists kpg
  ns_exists kpg-provider
  record namespace/kpg namespace/kpg-provider
  releases; crds
  own 'own_preflight ctx-a kpg'
  [ "$status" -eq 0 ]
}

@test "preflight passes on the playground's own earlier install" {
  ns_exists kpg
  record namespace/kpg helmrelease/kpg/kinference helmrelease/kpg/kinference-crds \
    crd/inferencepolicies.kinference.buoyant.io crd/httproutes.gateway.networking.k8s.io
  releases kinference:kpg:kinference-0.1.0-alpha.8 kinference-crds:kpg:kinference-crds-0.1.0-alpha.8
  crds inferencepolicies.kinference.buoyant.io httproutes.gateway.networking.k8s.io
  own 'own_preflight ctx-a kpg'
  [ "$status" -eq 0 ]
  no_mutating_calls
}

@test "preflight flags only the unrecorded items next to a recorded install" {
  ns_exists kpg
  record namespace/kpg helmrelease/kpg/kinference
  releases kinference:kpg:kinference-0.1.0-alpha.8 gateway:kpg:gateway-0.1.0-alpha.7
  crds inferencepolicies.kinference.buoyant.io
  own 'own_preflight ctx-a kpg'
  [ "$status" -eq 1 ]
  assert_output_has "helmrelease/kpg/gateway"
  assert_output_has "crd/inferencepolicies.kinference.buoyant.io"
  assert_output_lacks "helmrelease/kpg/kinference:"
  assert_output_has "2 conflict"
}

@test "preflight refuses an ownership ConfigMap the playground did not label" {
  reply kubectl "get configmap kinference-playground-owned -n kpg --ignore-not-found -o json" \
    '{"metadata":{"name":"kinference-playground-owned"},"data":{"entries":"namespace/kpg"}}'
  releases; crds
  own 'own_preflight ctx-a kpg'
  [ "$status" -eq 1 ]
  assert_output_has "not labelled"
}

@test "preflight dies when helm output is not a release list" {
  reply helm "list -A -a -o json" 'not json'
  crds
  own 'own_preflight ctx-a kpg'
  [ "$status" -eq 1 ]
  assert_output_has "helm list"
}

@test "with Helm 4, release listings have no -a (Helm 4 lists every status)" {
  reply helm "version --template {{.Version}}" v4.3.1
  reply helm "list -A -o json" '[{"name":"kinference","namespace":"default","chart":"kinference-0.1.0-alpha.8"}]'
  crds
  own 'own_preflight ctx-a kpg'
  assert_status 1
  assert_output_has "helmrelease/default/kinference"
  refute_log 'list .*-a '
}

@test "an unknown Helm major version stops the preflight" {
  reply helm "version --template {{.Version}}" v5.0.0
  own 'own_preflight ctx-a kpg'
  assert_status 1
  assert_output_has "helm version 'v5.0.0' is not supported"
}

@test "library functions leave no traps set" {
  releases; crds
  own 'trap "echo caller" EXIT; own_preflight ctx-a kpg; trap -p EXIT'
  [ "$status" -eq 0 ]
  assert_output_has "echo caller"
}

# --- own_record ------------------------------------------------------------

@test "own_record appends new entries once and labels the ConfigMap" {
  record namespace/kpg
  own 'own_record ctx-a helmrelease/kpg/kinference namespace/kpg crd/x.kinference.buoyant.io'
  [ "$status" -eq 0 ]
  grep -q 'kubectl --context ctx-a apply -f -' "$STUB_CALL_LOG"
  run jq -r '.data.entries' "$STUB_CALL_LOG.stdin"
  [ "$output" = "$(printf '%s\n' namespace/kpg helmrelease/kpg/kinference crd/x.kinference.buoyant.io)" ]
  run jq -r '.metadata | "\(.namespace) \(.name) \(.labels["app.kubernetes.io/managed-by"])"' "$STUB_CALL_LOG.stdin"
  [ "$output" = "kpg kinference-playground-owned kinference-playground" ]
}

@test "own_record leaves the ConfigMap untouched when every entry is already recorded" {
  record namespace/kpg helmrelease/kpg/kinference
  own 'own_record ctx-a helmrelease/kpg/kinference namespace/kpg'
  [ "$status" -eq 0 ]
  no_mutating_calls
}

@test "own_record keeps the recorded uids" {
  record_uids "x.kinference.buoyant.io/kpg/p uid-1" namespace/kpg x.kinference.buoyant.io/kpg/p
  own 'own_record ctx-a helmrelease/kpg/kinference'
  assert_status 0 || return 1
  run jq -r '.data.uids' "$STUB_CALL_LOG.stdin"
  assert_eq "x.kinference.buoyant.io/kpg/p uid-1" "$output"
}

@test "own_record_uid records the entry and replaces its uid, keeping the others" {
  record_uids "$(printf '%s\n' "a.kinference.buoyant.io/kpg/q uid-9" "x.kinference.buoyant.io/kpg/p uid-1")" \
    namespace/kpg x.kinference.buoyant.io/kpg/p
  own 'own_record_uid ctx-a x.kinference.buoyant.io/kpg/p uid-2'
  assert_status 0 || return 1
  run jq -r '.data.uids' "$STUB_CALL_LOG.stdin"
  assert_eq "$(printf '%s\n' "a.kinference.buoyant.io/kpg/q uid-9" "x.kinference.buoyant.io/kpg/p uid-2")" "$output" || return 1
  run jq -r '.data.entries' "$STUB_CALL_LOG.stdin"
  assert_eq "$(printf '%s\n' namespace/kpg x.kinference.buoyant.io/kpg/p)" "$output"
}

@test "own_record rejects a malformed entry and writes nothing" {
  own 'own_record ctx-a helmrelease/only-name'
  [ "$status" -eq 1 ]
  assert_output_has "helmrelease/only-name"
  no_mutating_calls
}
