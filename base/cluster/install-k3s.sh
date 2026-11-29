#!/usr/bin/env bash
# Runs INSIDE the playground VM, as root (the lima and libvirt providers pipe it
# to `sudo bash -s`). Installs the pinned k3s with the official installer, then
# waits until the node is Ready and CoreDNS (the kube-dns service) is available.
# Safe to run again: an installed k3s of the pinned version is left as is.
#
# Needs: INSTALL_K3S_VERSION (from pins.env), passed in the environment.
set -euo pipefail

: "${INSTALL_K3S_VERSION:?INSTALL_K3S_VERSION is not set; the provider passes it from pins.env}"

say() { printf '[install-k3s] %s\n' "$*" >&2; }
fail() { printf '[install-k3s] error: %s\n' "$*" >&2; exit 1; }

# k3s --version prints "k3s version v1.37.2+k3s1 (...)".
installed=""
if command -v k3s >/dev/null 2>&1; then
  installed="$(k3s --version | awk 'NR == 1 {print $3}')"
fi

if [ "$installed" = "$INSTALL_K3S_VERSION" ]; then
  say "k3s $installed already installed"
else
  if [ -n "$installed" ]; then
    fail "k3s $installed is installed but pins.env pins $INSTALL_K3S_VERSION; delete the VM (cluster-down) and run cluster-up again"
  fi
  say "installing k3s $INSTALL_K3S_VERSION"
  # Trim k3s for a small VM: no Traefik ingress, no service load balancer.
  # No bundled Gateway API CRDs either (k3s ships them as the gateway-api-crd
  # component): the demo installs its pinned Gateway API release itself.
  # The installer downloads the pinned release and checks its sha256.
  curl -sfL https://get.k3s.io |
    INSTALL_K3S_VERSION="$INSTALL_K3S_VERSION" \
      INSTALL_K3S_EXEC="server --disable=traefik --disable=servicelb --disable=gateway-api-crd --write-kubeconfig-mode=600" \
      sh - || fail "the k3s installer failed"
fi

kc() { k3s kubectl "$@"; }

# k3s returns before the node registers and before CoreDNS exists, so poll for
# each object, then wait for its condition.
wait_for() { # <what> <tries> <command>...
  local what="$1" tries="$2" i
  shift 2
  for ((i = 0; i < tries; i++)); do
    if "$@" >/dev/null 2>&1; then return 0; fi
    sleep 5
  done
  fail "timed out waiting for $what; inspect with: journalctl -u k3s"
}

wait_for "the node to register" 60 bash -c 'k3s kubectl get nodes --no-headers | grep -q .'
kc wait --for=condition=Ready node --all --timeout=300s >/dev/null ||
  fail "the node did not become Ready; inspect with: journalctl -u k3s"
wait_for "the CoreDNS deployment" 60 k3s kubectl -n kube-system get deployment coredns
# Not "wait --for=condition=Available": k3s's CoreDNS allows one unavailable
# replica, so that condition is true before any CoreDNS pod is ready.
# rollout status waits until every replica is available.
kc -n kube-system rollout status deployment/coredns --timeout=300s >/dev/null ||
  fail "CoreDNS (kube-dns) did not become available"
wait_for "the kube-dns service" 60 k3s kubectl -n kube-system get service kube-dns

# --disable accepts unknown names silently, so check that the Gateway API CRDs
# really are absent (a k3s rename of gateway-api-crd would bring them back).
crds="$(kc get crd -o name)" || fail "cannot list CRDs"
gw="$(grep '\.gateway\.networking\.k8s\.io$' <<<"$crds" || true)"
[ -z "$gw" ] || fail "k3s installed Gateway API CRDs although it runs with --disable=gateway-api-crd: $(tr '\n' ' ' <<<"$gw")"

say "node Ready, kube-dns available"
kc get nodes -o wide >&2
