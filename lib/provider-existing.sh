#!/usr/bin/env bash
# PROVIDER=existing: a cluster the reader already has, dedicated to the
# playground and disposable. Sourced by lib/provider.sh (source that file, not
# this one); do not execute.
#
# The playground never creates or deletes this cluster. It uses the kube
# context KUBE_CONTEXT from the reader's own kubeconfig.

existing_up() {
  local contexts
  need kubectl
  contexts="$(kubectl config get-contexts -o name)" || die "kubectl config get-contexts failed"
  grep -Fxq -- "$KUBE_CONTEXT" <<<"$contexts" ||
    die "kube context '$KUBE_CONTEXT' (KUBE_CONTEXT in config.local.env) is not in your kubeconfig; run 'kubectl config get-contexts' to list yours"
  kubectl --context "$KUBE_CONTEXT" get nodes >/dev/null ||
    die "cannot reach the cluster of kube context '$KUBE_CONTEXT'"
  log "using your existing cluster (context $KUBE_CONTEXT); the playground does not create or delete it"
}

existing_down() {
  log "PROVIDER=existing: your cluster (context $KUBE_CONTEXT) is left alone; nothing was deleted"
}
