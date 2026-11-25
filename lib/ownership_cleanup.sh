#!/usr/bin/env bash
# own_cleanup: delete only what the playground recorded. Sourced by
# lib/ownership.sh (source that file, not this one); do not execute.
#
#   own_cleanup <ctx>   reads the record in NAMESPACE (see lib/ownership.sh)
#
# Safety first: before deleting anything it checks
#   - every recorded namespace: lists every namespaced resource type
#     (kubectl api-resources --namespaced --verbs=list) and every object of
#     each type; an object outside the exception list in
#     lib/ownership_namespace.jq is a refusal, because deleting the namespace
#     would delete that object by cascade;
#   - every recorded CRD: each of its custom resources must be recorded or
#     belong to a recorded Helm release, because deleting a CRD deletes all of
#     its custom resources.
# If there is any refusal, it deletes nothing at all (the record stays, so a
# later run can finish), lists every refusal and exits non-zero.
# Otherwise it deletes, in order: Helm releases, other recorded objects,
# namespaces, CRDs last. Recorded items already gone are skipped.

# _own_ns_foreign <ctx> <ns> <release-names-json>: print each object in <ns>
# the playground may not delete, as <resource>/<name>.
_own_ns_foreign() {
  local ctx="$1" ns="$2" rels="$3" types res json items=""
  types="$(kubectl --context "$ctx" api-resources --namespaced --verbs=list -o name)" ||
    die "cannot list namespaced resource types (context $ctx)"
  [ -n "$types" ] || die "kubectl api-resources returned no namespaced resource types (context $ctx)"
  while read -r res; do
    [ -n "$res" ] || continue
    json="$(kubectl --context "$ctx" get "$res" -n "$ns" -o json)" ||
      die "cannot list $res in namespace $ns (context $ctx); refusing to delete what cannot be checked"
    jq -e '.items | type == "array"' >/dev/null 2>&1 <<<"$json" ||
      die "kubectl get $res -n $ns -o json did not return a list (context $ctx)"
    items+="$(jq -c --arg r "$res" '.items[] | . + {_res: $r}' <<<"$json")"$'\n'
  done <<<"$types"
  jq -rs --arg ns "$ns" --arg managed "$OWN_MANAGED_BY" --argjson rels "$rels" \
    -f "$_OWN_LIB/ownership_namespace.jq" <<<"$items" ||
    die "cannot evaluate the objects in namespace $ns"
}

# _own_crd_present <ctx> <crd>: true if the CRD exists.
_own_crd_present() {
  local out
  out="$(kubectl --context "$1" get crd "$2" --ignore-not-found -o name)" ||
    die "cannot read CRD $2 (context $1)"
  [ -n "$out" ]
}

# _own_crd_unrecorded <ctx> <crd> <entries> <releases-json>: print each custom
# resource of <crd> that is neither recorded nor part of a recorded Helm release
# (<releases-json> holds "<namespace>/<release>" strings).
_own_crd_unrecorded() {
  local ctx="$1" crd="$2" rec="$3" rels="$4" json list e
  json="$(kubectl --context "$ctx" get "$crd" -A -o json)" ||
    die "cannot list custom resources of $crd (context $ctx)"
  list="$(jq -r --arg crd "$crd" --argjson rels "$rels" '.items[]
    | (.metadata.annotations // {}) as $a
    | select(any($rels[]; . == "\($a["meta.helm.sh/release-namespace"])/\($a["meta.helm.sh/release-name"])") | not)
    | if .metadata.namespace then "\($crd)/\(.metadata.namespace)/\(.metadata.name)"
      else "\($crd)/\(.metadata.name)" end' <<<"$json")" ||
    die "kubectl get $crd -A -o json did not return a list (context $ctx)"
  while read -r e; do
    [ -n "$e" ] || continue
    _own_recorded "$e" "$rec" || printf '%s\n' "$e"
  done <<<"$list"
}

# _own_release_present <ctx> <ns> <name>: true if the Helm release exists.
_own_release_present() {
  local json
  json="$(helm --kube-context "$1" list -n "$2" -a -o json)" || die "helm list -n $2 failed (context $1)"
  jq -e --arg n "$3" 'type == "array" and any(.[]; .name == $n)' >/dev/null 2>&1 <<<"$json"
}

own_cleanup() {
  local ctx="${1:-}" rec e rest ns name res releases=() others=() namespaces=() crds=()
  local refusals=() present_crds=() rels_json line r
  [ -n "$ctx" ] || die "usage: own_cleanup <kube-context>"
  [ -n "${NAMESPACE:-}" ] || die "own_cleanup: NAMESPACE is not set; call config_load first"
  rec="$(_own_read_record "$ctx" "$NAMESPACE")" || exit 1
  if [ -z "$rec" ]; then
    log "nothing recorded in ConfigMap $OWN_RECORD_NAME (namespace $NAMESPACE); nothing to clean up"
    return 0
  fi
  while read -r e; do
    case "$e" in
      helmrelease/*) releases+=("${e#helmrelease/}") ;;
      namespace/*) namespaces+=("${e#namespace/}") ;;
      crd/*) crds+=("${e#crd/}") ;;
      *) others+=("$e") ;;
    esac
  done <<<"$rec"

  for ns in ${namespaces[@]+"${namespaces[@]}"}; do
    rels_json="$(for r in ${releases[@]+"${releases[@]}"}; do
      if [ "${r%%/*}" = "$ns" ]; then printf '%s\n' "${r#*/}"; fi; done | jq -R . | jq -sc .)"
    line="$(_own_ns_foreign "$ctx" "$ns" "$rels_json")" || exit 1
    while read -r r; do
      if [ -n "$r" ]; then refusals+=("namespace/$ns: holds $r, which the playground did not create"); fi
    done <<<"$line"
  done
  rels_json="$(printf '%s\n' ${releases[@]+"${releases[@]}"} | jq -R . | jq -sc 'map(select(. != ""))')"
  for name in ${crds[@]+"${crds[@]}"}; do
    _own_crd_present "$ctx" "$name" || continue
    present_crds+=("$name")
    line="$(_own_crd_unrecorded "$ctx" "$name" "$rec" "$rels_json")" || exit 1
    while read -r r; do
      if [ -n "$r" ]; then refusals+=("crd/$name: has custom resource $r, which the playground did not create"); fi
    done <<<"$line"
  done
  if [ "${#refusals[@]}" -gt 0 ]; then
    for r in "${refusals[@]}"; do printf '  %s\n' "$r" >&2; done
    die "${#refusals[@]} refusal(s) (listed above): deleting these would delete objects the playground did not create. Nothing was deleted. Move or remove those objects, then run cleanup again"
  fi

  for r in ${releases[@]+"${releases[@]}"}; do
    ns="${r%%/*}"; name="${r#*/}"
    _own_release_present "$ctx" "$ns" "$name" || continue
    helm --kube-context "$ctx" uninstall "$name" -n "$ns" --wait ||
      die "helm uninstall $name -n $ns failed (context $ctx)"
  done
  for e in ${others[@]+"${others[@]}"}; do
    res="${e%%/*}"; rest="${e#*/}"
    if [[ "$rest" == */* ]]; then
      kubectl --context "$ctx" delete "$res" "${rest#*/}" -n "${rest%%/*}" --ignore-not-found --wait=true
    else
      kubectl --context "$ctx" delete "$res" "$rest" --ignore-not-found --wait=true
    fi || die "cannot delete $e (context $ctx)"
  done
  for ns in ${namespaces[@]+"${namespaces[@]}"}; do
    kubectl --context "$ctx" delete namespace "$ns" --ignore-not-found --wait=true ||
      die "cannot delete namespace $ns (context $ctx)"
  done
  for name in ${present_crds[@]+"${present_crds[@]}"}; do
    kubectl --context "$ctx" delete crd "$name" --ignore-not-found --wait=true ||
      die "cannot delete CRD $name (context $ctx)"
  done
}
