load helpers

# cluster/install-k3s.sh against a k3s stub (fixture tool "k3s"); k3s is
# already installed at the pinned version, so only the checks run.

setup() {
  WORK="$(mktemp -d)"
  export STUB_CALL_LOG="$WORK/calls.log" STUB_FIXTURES="$WORK/fixtures"
  : > "$STUB_CALL_LOG"
  FAKEBIN="$WORK/fakebin"; mkdir -p "$FAKEBIN"
  printf '#!/usr/bin/env bash\nsource %q\nfixture_stub k3s --no-context-flag "$@"\n' \
    "$REPO_ROOT/test/stubs/fixture-stub.bash" > "$FAKEBIN/k3s"
  chmod +x "$FAKEBIN/k3s"
  reply k3s "--version" "k3s version v1.37.2+k3s1 (abcdef)"
  reply k3s "kubectl get nodes --no-headers" "node1 Ready control-plane 1m v1.37.2+k3s1"
}

teardown() { rm -rf "$WORK"; }

install_k3s() {
  run env PATH="$FAKEBIN:/usr/bin:/bin" INSTALL_K3S_VERSION=v1.37.2+k3s1 \
    bash "$REPO_ROOT/demos/routing-policy/cluster/install-k3s.sh"
}

@test "install-k3s passes when no Gateway API CRD exists" {
  reply k3s "kubectl get crd -o name" "customresourcedefinition.apiextensions.k8s.io/helmcharts.helm.cattle.io"
  install_k3s
  assert_status 0
  assert_output_has "already installed"
  assert_log '^k3s kubectl -n kube-system rollout status deployment/coredns'
}

@test "install-k3s fails if k3s brought Gateway API CRDs" {
  reply k3s "kubectl get crd -o name" "customresourcedefinition.apiextensions.k8s.io/gateways.gateway.networking.k8s.io"
  install_k3s
  assert_status 1
  assert_output_has "gateways.gateway.networking.k8s.io"
  assert_output_has "gateway-api-crd"
}
