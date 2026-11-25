#!/usr/bin/env bash
# own_cleanup: delete only what the playground recorded. Sourced by
# lib/ownership.sh (source that file, not this one); do not execute.
#
#   own_cleanup <ctx>   reads the record in NAMESPACE (see lib/ownership.sh)
#
# Deleting a namespace deletes everything in it, and deleting a CRD deletes
# every custom resource of it, so before deleting anything it checks:
#   - every recorded namespace: lists every namespaced resource type
#     (kubectl api-resources --namespaced --verbs=list) and every object of
#     each type; an object outside the exception list in
#     lib/ownership_namespace.jq is a refusal;
#   - every recorded CRD that exists, and every existing CRD in OWN_CRD_GROUPS
#     whether recorded or not (uninstalling a CRD chart may delete the CRDs it
#     installed): each custom resource must be recorded or carry the Helm
#     annotations of a recorded release. This check deliberately ignores the
#     managed-by label, which the namespace check accepts: a custom resource
#     anywhere in the cluster must be recorded by name (it fails closed).
# If there is any refusal, it deletes nothing, lists every refusal and exits
# non-zero.
#
# Otherwise it deletes, in order: Helm releases, other recorded objects,
# recorded CRDs, then recorded namespaces with NAMESPACE (which holds the
# record) last, so a failure at any step leaves the record for a rerun.
# Immediately before each CRD and each namespace delete it repeats that
# item's check; a late refusal stops cleanup there (exit non-zero, record
# kept). Recorded items already gone are skipped.

# _own_ns_refusals <ctx> <ns> <release-names-json>: print one refusal line per
# object in <ns> the playground may not delete.
_own_ns_refusals() {
  local ctx="$1" ns="$2" rels="$3" types res json items="" found r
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
  found="$(jq -rs --arg ns "$ns" --arg managed "$OWN_MANAGED_BY" --argjson rels "$rels" \
    -f "$_OWN_LIB/ownership_namespace.jq" <<<"$items")" ||
    die "cannot evaluate the objects in namespace $ns"
  while read -r r; do
    if [ -n "$r" ]; then printf 'namespace/%s: holds %s, which the playground did not create\n' "$ns" "$r"; fi
  done <<<"$found"
}

# _own_crd_refusals <ctx> <crd> <entries> <releases-json>: print one refusal
# line per custom resource of <crd> that is neither recorded nor part of a
# recorded Helm release (<releases-json> holds "<namespace>/<release>" strings).
_own_crd_refusals() {
  local ctx="$1" crd="$2" rec="$3" rels="$4" json list e
  json="$(kubectl --context "$ctx" get "$crd" -A -o json)" ||
    die "cannot list custom resources of $crd (context $ctx)"
  jq -e '.items | type == "array"' >/dev/null 2>&1 <<<"$json" ||
    die "kubectl get $crd -A -o json did not return a list (context $ctx)"
  list="$(jq -r --arg crd "$crd" --argjson rels "$rels" '.items[]
    | (.metadata.annotations // {}) as $a
    | select(any($rels[]; . == "\($a["meta.helm.sh/release-namespace"])/\($a["meta.helm.sh/release-name"])") | not)
    | if .metadata.namespace then "\($crd)/\(.metadata.namespace)/\(.metadata.name)"
      else "\($crd)/\(.metadata.name)" end' <<<"$json")" ||
    die "cannot evaluate the custom resources of $crd"
  while read -r e; do
    [ -n "$e" ] || continue
    _own_recorded "$e" "$rec" ||
      printf 'crd/%s: has custom resource %s, which the playground did not create\n' "$crd" "$e"
  done <<<"$list"
}

# _own_refuse <message> <refusal-lines>: if there are refusal lines, print them
# and die with <message>.
_own_refuse() {
  [ -n "$2" ] || return 0
  printf '%s\n' "$2" | sed 's/^/  /' >&2
  die "$(printf '%s\n' "$2" | grep -c .) refusal(s) (listed above): $1"
}

# _own_crd_present <ctx> <crd>: true if the CRD exists.
_own_crd_present() {
  local out
  out="$(kubectl --context "$1" get crd "$2" --ignore-not-found -o name)" ||
    die "cannot read CRD $2 (context $1)"
  [ -n "$out" ]
}

# _own_release_present <ctx> <ns> <name>: true if the Helm release exists.
_own_release_present() {
  local json
  json="$(helm --kube-context "$1" list -n "$2" -a -o json)" || die "helm list -n $2 failed (context $1)"
  jq -e --arg n "$3" 'type == "array" and any(.[]; .name == $n)' >/dev/null 2>&1 <<<"$json"
}

# _own_ns_releases <ns> <namespace/release>...: JSON array of the release names in <ns>.
_own_ns_releases() {
  local ns="$1" r
  shift
  for r in "$@"; do
    if [ "${r%%/*}" = "$ns" ]; then printf '%s\n' "${r#*/}"; fi
  done | jq -R . | jq -sc .
}

own_cleanup() {
  local ctx="${1:-}" rec e rest ns name res g group crd_json refusals="" rels_json
  local releases=() others=() namespaces=() crds=() check_crds=() delete_crds=()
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
      namespace/*) [ "${e#namespace/}" = "$NAMESPACE" ] || namespaces+=("${e#namespace/}") ;;
      crd/*) crds+=("${e#crd/}") ;;
      *) others+=("$e") ;;
    esac
  done <<<"$rec"
  # The namespace holding the record goes last.
  if _own_recorded "namespace/$NAMESPACE" "$rec"; then namespaces+=("$NAMESPACE"); fi
  rels_json="$(printf '%s\n' ${releases[@]+"${releases[@]}"} | jq -R . | jq -sc 'map(select(. != ""))')"

  # CRDs to check: recorded ones that exist, and every existing CRD in OWN_CRD_GROUPS.
  crd_json="$(kubectl --context "$ctx" get crd -o json)" || die "cannot list CRDs (context $ctx)"
  jq -e '.items | type == "array"' >/dev/null 2>&1 <<<"$crd_json" ||
    die "kubectl get crd -o json did not return a CRD list (context $ctx)"
  while IFS=$'\t' read -r name group; do
    [ -n "$name" ] || continue
    if _own_in "$name" ${crds[@]+"${crds[@]}"}; then
      delete_crds+=("$name"); check_crds+=("$name"); continue
    fi
    for g in "${OWN_CRD_GROUPS[@]}"; do
      if [ "$group" = "$g" ] || [[ "$group" == *".$g" ]]; then check_crds+=("$name"); break; fi
    done
  done <<<"$(jq -r '.items[] | [.metadata.name, .spec.group] | @tsv' <<<"$crd_json")"

  for ns in ${namespaces[@]+"${namespaces[@]}"}; do
    refusals+="$(_own_ns_refusals "$ctx" "$ns" "$(_own_ns_releases "$ns" ${releases[@]+"${releases[@]}"})")" || exit 1
    refusals+=$'\n'
  done
  for name in ${check_crds[@]+"${check_crds[@]}"}; do
    refusals+="$(_own_crd_refusals "$ctx" "$name" "$rec" "$rels_json")" || exit 1
    refusals+=$'\n'
  done
  _own_refuse "deleting these would delete objects the playground did not create. Nothing was deleted. Move or remove those objects, then run cleanup again" \
    "$(printf '%s' "$refusals" | grep -v '^$' || true)"

  for e in ${releases[@]+"${releases[@]}"}; do
    ns="${e%%/*}"; name="${e#*/}"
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
  for name in ${delete_crds[@]+"${delete_crds[@]}"}; do
    _own_crd_present "$ctx" "$name" || continue
    refusals="$(_own_crd_refusals "$ctx" "$name" "$rec" "$rels_json")" || exit 1
    _own_refuse "found just before deleting CRD $name; cleanup stopped there and the record is kept. Move or remove those objects, then run cleanup again" "$refusals"
    kubectl --context "$ctx" delete crd "$name" --ignore-not-found --wait=true ||
      die "cannot delete CRD $name (context $ctx)"
  done
  for ns in ${namespaces[@]+"${namespaces[@]}"}; do
    refusals="$(_own_ns_refusals "$ctx" "$ns" "$(_own_ns_releases "$ns" ${releases[@]+"${releases[@]}"})")" || exit 1
    _own_refuse "found just before deleting namespace $ns; cleanup stopped there and the record is kept. Move or remove those objects, then run cleanup again" "$refusals"
    kubectl --context "$ctx" delete namespace "$ns" --ignore-not-found --wait=true ||
      die "cannot delete namespace $ns (context $ctx)"
  done
}
