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
#     installed): each custom resource must be recorded, carry the Helm
#     annotations of a recorded release, or have exactly one ownerReference, a
#     controller reference to a recorded custom resource in the same namespace
#     whose live uid matches (Kinference creates a BackendBinding for each
#     pool this way). This check deliberately ignores the managed-by label,
#     which the namespace check accepts: a custom resource anywhere in the
#     cluster must be recorded by name, or owned by one that is (it fails closed).
# If there is any refusal, it deletes nothing, lists every refusal and exits
# non-zero.
#
# Entries of the form pool-destination/<demo>/<workerset> stand for a
# destination in the pool, not an object: deleting the pool removes them.
#
# Otherwise it deletes, in order:
#   1. other recorded objects, newest first, each with foreground cascading
#      (custom resources go while their controllers still run, so nothing is
#      left waiting on a finalizer, and before a CRD chart's uninstall removes
#      their type; a recorded custom resource whose CRD is already gone is
#      skipped);
#   2. Helm releases, newest first (the controllers before their CRD charts);
#      before each uninstall it repeats the CRD check for every CRD carrying
#      that release's Helm annotations, since the uninstall may delete them;
#   3. recorded CRDs;
#   4. recorded namespaces, NAMESPACE (which holds the record) last,
# so a failure at any step leaves the record for a rerun. Immediately before
# each release uninstall (its CRDs), CRD delete and namespace delete it
# repeats that item's check. Objects
# whose owner was just deleted are removed by Kubernetes garbage collection a
# little later, so a recheck that still finds refusals looks again, every
# OWN_GC_POLL_SECONDS (default 2), for up to OWN_GC_WAIT_SECONDS (default 180)
# before it gives up. A late refusal stops cleanup there (exit non-zero,
# record kept). Recorded items already gone are skipped.

# _own_ns_refusals <ctx> <ns> <release-names-json> <entries> <uids>: print one
# refusal line per object in <ns> the playground may not delete. <entries> is
# the ownership record, one entry per line; <uids> its "<entry> <uid>" lines.
_own_ns_refusals() {
  local ctx="$1" ns="$2" rels="$3" entries="$4" uids need types res json items="" one found r recorded
  recorded="$(printf '%s\n' "$entries" | jq -R . | jq -sc 'map(select(. != ""))')" ||
    die "cannot read the ownership record entries"
  uids="$(_own_uids_json "$5")" || die "cannot read the ownership record uids"
  need="$(printf '%s\n' "${OWN_UID_REQUIRED[@]}" | jq -R . | jq -sc .)" ||
    die "cannot list the resource types that need a recorded uid"
  types="$(kubectl --context "$ctx" api-resources --namespaced --verbs=list -o name)" ||
    die "cannot list namespaced resource types (context $ctx)"
  [ -n "$types" ] || die "kubectl api-resources returned no namespaced resource types (context $ctx)"
  while read -r res; do
    [ -n "$res" ] || continue
    json="$(kubectl --context "$ctx" get "$res" -n "$ns" -o json)" ||
      die "cannot list $res in namespace $ns (context $ctx); refusing to delete what cannot be checked"
    jq -e '.items | type == "array"' >/dev/null 2>&1 <<<"$json" ||
      die "kubectl get $res -n $ns -o json did not return a list (context $ctx)"
    # Captured and checked: set -e is off in here (the caller runs this in a
    # condition), and a failure must not drop this type from the check.
    one="$(jq -c --arg r "$res" '.items[] | . + {_res: $r}' <<<"$json")" ||
      die "cannot read $res in namespace $ns (context $ctx); refusing to delete what cannot be checked"
    items+="$one"$'\n'
  done <<<"$types"
  found="$(jq -rs --arg ns "$ns" --arg managed "$OWN_MANAGED_BY" --argjson rels "$rels" \
    --argjson recorded "$recorded" --argjson uids "$uids" --argjson need "$need" -f "$_OWN_LIB/ownership_namespace.jq" <<<"$items")" ||
    die "cannot evaluate the objects in namespace $ns"
  while read -r r; do
    if [ -n "$r" ]; then printf 'namespace/%s: holds %s, which the playground did not create\n' "$ns" "$r"; fi
  done <<<"$found"
}

# _own_owner_ok <ctx> <ns> <apiVersion> <kind> <name> <uid> <entries>: true if
# the owner is a recorded custom resource in <ns> whose live uid is <uid>.
# The CRD for the owner's kind comes from _OWN_CRD_JSON (set by own_cleanup).
_own_owner_ok() {
  local ctx="$1" ns="$2" api="$3" kind="$4" name="$5" uid="$6" rec="$7" crd entry json
  [[ "$api" == */* ]] || return 1
  crd="$(jq -r --arg g "${api%/*}" --arg k "$kind" \
    '[.items[] | select(.spec.group == $g and .spec.names.kind == $k) | .metadata.name][0] // empty' \
    <<<"$_OWN_CRD_JSON")" || return 1
  [ -n "$crd" ] || return 1
  if [ -n "$ns" ]; then entry="$crd/$ns/$name"; else entry="$crd/$name"; fi
  _own_recorded "$entry" "$rec" || return 1
  # The owner's CRD may already be gone during cleanup (its chart was
  # uninstalled): then the owner is gone too, which is "not ok", not an error;
  # a late recheck keeps looking while garbage collection removes the dependent.
  _own_crd_present "$ctx" "$crd" || return 1
  if [ -n "$ns" ]; then
    json="$(kubectl --context "$ctx" get "$crd" "$name" -n "$ns" --ignore-not-found -o json)"
  else
    json="$(kubectl --context "$ctx" get "$crd" "$name" --ignore-not-found -o json)"
  fi || die "cannot read $entry (context $ctx)"
  [ -n "$json" ] && [ "$(jq -r '.metadata.uid' <<<"$json")" = "$uid" ]
}

# _own_crd_refusals <ctx> <crd> <entries> <releases-json> <uids>: print one
# refusal line per custom resource of <crd> that is neither recorded (with the
# recorded uid, when <uids> holds one for it; a uid is required for the types
# in OWN_UID_REQUIRED), nor part of a recorded Helm
# release (<releases-json> holds "<namespace>/<release>" strings), nor
# controlled by a recorded custom resource.
_own_crd_refusals() {
  local ctx="$1" crd="$2" rec="$3" rels="$4" uids="$5" json list e ns api kind name uid self want
  json="$(kubectl --context "$ctx" get "$crd" -A -o json)" ||
    die "cannot list custom resources of $crd (context $ctx)"
  jq -e '.items | type == "array"' >/dev/null 2>&1 <<<"$json" ||
    die "kubectl get $crd -A -o json did not return a list (context $ctx)"
  list="$(jq -r --arg crd "$crd" --argjson rels "$rels" '.items[]
    | (.metadata.annotations // {}) as $a
    | select(any($rels[]; . == "\($a["meta.helm.sh/release-namespace"])/\($a["meta.helm.sh/release-name"])") | not)
    | (.metadata.ownerReferences // []) as $o
    | (if ($o | length) == 1 and $o[0].controller == true then $o[0] else {} end) as $c
    | [ (if .metadata.namespace then "\($crd)/\(.metadata.namespace)/\(.metadata.name)"
         else "\($crd)/\(.metadata.name)" end),
        (.metadata.namespace // ""), ($c.apiVersion // ""), ($c.kind // ""),
        ($c.name // ""), ($c.uid // ""), (.metadata.uid // "") ] | join("\u001f")' <<<"$json")" ||
    die "cannot evaluate the custom resources of $crd"
  while IFS=$'\037' read -r e ns api kind name uid self; do
    [ -n "$e" ] || continue
    if _own_recorded "$e" "$rec"; then
      want="$(_own_uid_of "$e" "$uids")"
      if [ -z "$want" ] && _own_in "$crd" "${OWN_UID_REQUIRED[@]}"; then
        if [ -n "$ns" ]; then name="kubectl --context $ctx -n $ns delete $crd ${e##*/}"; else name="kubectl --context $ctx delete $crd ${e##*/}"; fi
        printf 'crd/%s: has custom resource %s, which is recorded without a uid, so the playground cannot tell that it created it. If it is yours to remove, delete it by hand (%s), then run uninstall again\n' \
          "$crd" "$e" "$name"
        continue
      fi
      if [ -z "$want" ] || [ "$want" = "$self" ]; then continue; fi
      printf 'crd/%s: has custom resource %s with uid %s, but the playground recorded uid %s for it (it was created again outside the playground)\n' \
        "$crd" "$e" "${self:-unknown}" "$want"
      continue
    fi
    if [ -n "$uid" ] && _own_owner_ok "$ctx" "$ns" "$api" "$kind" "$name" "$uid" "$rec"; then continue; fi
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

# _own_late_refusals <check> <args>...: run the refusal check until it prints
# nothing or OWN_GC_WAIT_SECONDS have passed; print what the last run printed.
_own_late_refusals() {
  local out end=$((SECONDS + ${OWN_GC_WAIT_SECONDS:-180}))
  while :; do
    out="$("$@")" || exit 1
    out="$(printf '%s' "$out" | grep -v '^$' || true)"
    [ -n "$out" ] || return 0
    if [ "$SECONDS" -ge "$end" ]; then printf '%s\n' "$out"; return 0; fi
    sleep "${OWN_GC_POLL_SECONDS:-2}"
  done
}

# _own_crd_present <ctx> <crd>: true if the CRD exists.
_own_crd_present() {
  local out
  out="$(kubectl --context "$1" get crd "$2" --ignore-not-found -o name)" ||
    die "cannot read CRD $2 (context $1)"
  [ -n "$out" ]
}

# _own_custom_resource_type <resource>: true if <resource> is in OWN_CRD_GROUPS.
_own_custom_resource_type() {
  local g
  for g in "${OWN_CRD_GROUPS[@]}"; do [[ "$1" == *".$g" ]] && return 0; done
  return 1
}

# _own_release_crds <ctx> <ns> <release>: print the existing CRDs that carry
# the Helm annotations of <release> in <ns>, one per line.
_own_release_crds() {
  local json
  json="$(kubectl --context "$1" get crd -o json)" || die "cannot list CRDs (context $1)"
  jq -e '.items | type == "array"' >/dev/null 2>&1 <<<"$json" ||
    die "kubectl get crd -o json did not return a CRD list (context $1)"
  jq -r --arg ns "$2" --arg r "$3" '.items[]
    | select(.metadata.annotations["meta.helm.sh/release-name"] == $r
        and .metadata.annotations["meta.helm.sh/release-namespace"] == $ns) | .metadata.name' <<<"$json"
}

# _own_release_present <ctx> <ns> <name>: true if the Helm release exists.
_own_release_present() {
  local json
  json="$(own_helm_list "$1" -n "$2")" || die "helm list -n $2 failed (context $1)"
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

# _own_delete_object <ctx> <entry>: delete one recorded object (not a release,
# namespace or CRD), waiting for its dependents.
_own_delete_object() {
  local ctx="$1" e="$2" res rest
  res="${e%%/*}"; rest="${e#*/}"
  if _own_custom_resource_type "$res" && ! _own_crd_present "$ctx" "$res"; then
    log "skipping $e: its CRD is already gone"
    return 0
  fi
  if [[ "$rest" == */* ]]; then
    kubectl --context "$ctx" delete "$res" "${rest#*/}" -n "${rest%%/*}" --ignore-not-found --wait=true --cascade=foreground
  else
    kubectl --context "$ctx" delete "$res" "$rest" --ignore-not-found --wait=true --cascade=foreground
  fi || die "cannot delete $e (context $ctx)"
}

own_cleanup() {
  local ctx="${1:-}" rec uids e ns name g group refusals="" rels_json i crd rel_crds nsrels crd_rows
  local releases=() others=() namespaces=() crds=() check_crds=() delete_crds=()
  [ -n "$ctx" ] || die "usage: own_cleanup <kube-context>"
  [ -n "${NAMESPACE:-}" ] || die "own_cleanup: NAMESPACE is not set; call config_load first"
  _own_load "$ctx"
  rec="$_OWN_REC"; uids="$_OWN_UIDS"
  if [ -z "$rec" ]; then
    log "nothing recorded in ConfigMap $OWN_RECORD_NAME (namespace $NAMESPACE); nothing to clean up"
    return 0
  fi
  while read -r e; do
    case "$e" in
      helmrelease/*) releases+=("${e#helmrelease/}") ;;
      namespace/*) [ "${e#namespace/}" = "$NAMESPACE" ] || namespaces+=("${e#namespace/}") ;;
      crd/*) crds+=("${e#crd/}") ;;
      # A destination in the pool, not an object: it goes with the pool.
      pool-destination/*) ;;
      *) others+=("$e") ;;
    esac
  done <<<"$rec"
  # The namespace holding the record goes last.
  if _own_recorded "namespace/$NAMESPACE" "$rec"; then namespaces+=("$NAMESPACE"); fi
  rels_json="$(printf '%s\n' ${releases[@]+"${releases[@]}"} | jq -R . | jq -sc 'map(select(. != ""))')" ||
    die "cannot list the recorded Helm releases"

  # CRDs to check: recorded ones that exist, and every existing CRD in OWN_CRD_GROUPS.
  _OWN_CRD_JSON="$(kubectl --context "$ctx" get crd -o json)" || die "cannot list CRDs (context $ctx)"
  jq -e '.items | type == "array"' >/dev/null 2>&1 <<<"$_OWN_CRD_JSON" ||
    die "kubectl get crd -o json did not return a CRD list (context $ctx)"
  crd_rows="$(jq -r '.items[] | [.metadata.name, .spec.group] | @tsv' <<<"$_OWN_CRD_JSON")" ||
    die "cannot read the CRD list (context $ctx)"
  while IFS=$'\t' read -r name group; do
    [ -n "$name" ] || continue
    if _own_in "$name" ${crds[@]+"${crds[@]}"}; then
      delete_crds+=("$name"); check_crds+=("$name"); continue
    fi
    for g in "${OWN_CRD_GROUPS[@]}"; do
      if [ "$group" = "$g" ] || [[ "$group" == *".$g" ]]; then check_crds+=("$name"); break; fi
    done
  done <<<"$crd_rows"

  for ns in ${namespaces[@]+"${namespaces[@]}"}; do
    nsrels="$(_own_ns_releases "$ns" ${releases[@]+"${releases[@]}"})" || exit 1
    refusals+="$(_own_ns_refusals "$ctx" "$ns" "$nsrels" "$rec" "$uids")" || exit 1
    refusals+=$'\n'
  done
  for name in ${check_crds[@]+"${check_crds[@]}"}; do
    refusals+="$(_own_crd_refusals "$ctx" "$name" "$rec" "$rels_json" "$uids")" || exit 1
    refusals+=$'\n'
  done
  _own_refuse "deleting these would delete objects the playground did not create. Nothing was deleted. Move or remove those objects, then run cleanup again" \
    "$(printf '%s' "$refusals" | grep -v '^$' || true)"

  for ((i = ${#others[@]} - 1; i >= 0; i--)); do
    _own_delete_object "$ctx" "${others[$i]}"
  done
  for ((i = ${#releases[@]} - 1; i >= 0; i--)); do
    ns="${releases[$i]%%/*}"; name="${releases[$i]#*/}"
    _own_release_present "$ctx" "$ns" "$name" || continue
    # Uninstalling a release deletes the CRDs it templates, and with them
    # every custom resource of those kinds: recheck them first. The list is
    # captured first so that a failure to read it stops cleanup (a failing
    # $(...) in a for list would only empty the list).
    rel_crds="$(_own_release_crds "$ctx" "$ns" "$name")" || exit 1
    while read -r crd; do
      [ -n "$crd" ] || continue
      refusals="$(_own_late_refusals _own_crd_refusals "$ctx" "$crd" "$rec" "$rels_json" "$uids")" || exit 1
      _own_refuse "found just before uninstalling Helm release $name, which would delete CRD $crd; cleanup stopped there and the record is kept. Move or remove those objects, then run cleanup again" "$refusals"
    done <<<"$rel_crds"
    helm --kube-context "$ctx" uninstall "$name" -n "$ns" --wait ||
      die "helm uninstall $name -n $ns failed (context $ctx)"
  done
  for name in ${delete_crds[@]+"${delete_crds[@]}"}; do
    _own_crd_present "$ctx" "$name" || continue
    refusals="$(_own_late_refusals _own_crd_refusals "$ctx" "$name" "$rec" "$rels_json" "$uids")" || exit 1
    _own_refuse "found just before deleting CRD $name; cleanup stopped there and the record is kept. Move or remove those objects, then run cleanup again" "$refusals"
    kubectl --context "$ctx" delete crd "$name" --ignore-not-found --wait=true ||
      die "cannot delete CRD $name (context $ctx)"
  done
  for ns in ${namespaces[@]+"${namespaces[@]}"}; do
    nsrels="$(_own_ns_releases "$ns" ${releases[@]+"${releases[@]}"})" || exit 1
    refusals="$(_own_late_refusals _own_ns_refusals "$ctx" "$ns" "$nsrels" "$rec" "$uids")" || exit 1
    _own_refuse "found just before deleting namespace $ns; cleanup stopped there and the record is kept. Move or remove those objects, then run cleanup again" "$refusals"
    kubectl --context "$ctx" delete namespace "$ns" --ignore-not-found --wait=true ||
      die "cannot delete namespace $ns (context $ctx)"
  done
}
