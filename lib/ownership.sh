#!/usr/bin/env bash
# Ownership record and conflict checks. Source this (after lib/common.sh); do not execute.
#
#   own_preflight <ctx> <ns>     read-only: die listing every inventory item that exists
#                                without the playground's record (a conflict)
#   own_record <ctx> <entry>...  add entries to the ownership record (needs NAMESPACE)
#   own_record_uid <ctx> <entry> <uid>  record an entry with the uid of the object created
#   own_record_owned <ctx> <owner> <entry>...
#                                record entries tagged with an owner (a demo's
#                                additions, lib/additions.sh)
#   own_owned <ctx> <owner>      print the entries tagged <owner>, in record order
#   own_forget <ctx> <entry>...  drop entries (and their uid and owner lines)
#                                from the record, once what they stand for is gone
#   own_cleanup <ctx>            delete only recorded objects (lib/ownership_cleanup.sh)
#
# PROVIDER=existing means a dedicated, disposable cluster: the playground does
# not coexist with another Kinference or gateway installation, so anything in
# the inventory below that the playground did not record stops the install.
#
# The ownership record is the ConfigMap kinference-playground-owned in the
# playground namespace (NAMESPACE), labelled
# app.kubernetes.io/managed-by=kinference-playground. Its data key "entries"
# holds one entry per line, in one of these forms:
#   helmrelease/<namespace>/<release>   a Helm release
#   namespace/<name>                    a namespace
#   crd/<name>                          a CustomResourceDefinition
#   <resource>/<namespace>/<name>       any other namespaced object; <resource> is
#                                       a name kubectl get accepts (deployments.apps),
#                                       for a custom resource its CRD name
#   <resource>/<name>                   any other cluster-scoped object
# e.g. crd/inferencepolicies.kinference.buoyant.io,
#      inferencepolicies.kinference.buoyant.io/kpg/route-by-model.
# One more form stands for no object of its own:
#   pool-destination/<demo>/<workerset>  a destination a demo's additions
#                                       added to the pool (lib/additions.sh);
#                                       cleanup skips it, since the pool goes
#                                       with its own entry
# Its data key "uids", when present, holds "<entry> <uid>" lines: the uid of
# an object policy-apply created (own_record_uid). Such an entry stands only
# for the object with that uid; cleanup refuses a same-named object with
# another uid (deleted and created again outside the playground).
# Its data key "owners", when present, holds "<entry> <owner>" lines: the
# demo whose additions created the entry (own_record_owned). An entry with
# no owner line belongs to the base install. A demo's additions remove only
# the entries tagged with its name.

# --- Inventory: what install creates (one place; install and cleanup reuse it) ---

OWN_RECORD_NAME=kinference-playground-owned
OWN_MANAGED_BY=kinference-playground

# Helm charts install uses. Each is installed as a release named after its chart,
# in the playground namespace. A release of any of these charts anywhere in the
# cluster, or a release with one of these names in the playground namespace, is
# a conflict unless recorded. Order: the order install applies them.
OWN_HELM_CHARTS=(gateway-crds gateway kinference-crds kinference)

# CRD API groups install brings in. A CRD whose group is one of these, or ends
# in ".<group>", is a conflict unless recorded.
#   gateway.networking.k8s.io  Gateway API standard-install.yaml (GWAPI_VERSION)
#   gateway.linkerd.io         the gateway-crds chart (GatewayBackend)
#   kinference.buoyant.io      the kinference-crds chart (InferencePolicy and others)
OWN_CRD_GROUPS=(gateway.networking.k8s.io gateway.linkerd.io kinference.buoyant.io)

# Other cluster-scoped objects install creates, as record entries: the
# ValidatingAdmissionPolicy and its binding in standard-install.yaml. Each is
# a conflict if it exists unrecorded.
OWN_CLUSTER_OBJECTS=(
  validatingadmissionpolicies.admissionregistration.k8s.io/safe-upgrades.gateway.networking.k8s.io
  validatingadmissionpolicybindings.admissionregistration.k8s.io/safe-upgrades.gateway.networking.k8s.io
)

# Namespaces install creates (own_namespaces): the configured NAMESPACE, and
# NAMESPACE plus this suffix for the provider stand-in, which plays a model
# provider outside the playground's own namespace. Each is recorded as
# namespace/<name>; install creates only these, so an unrecorded one that
# already exists is a conflict.
OWN_PROVIDER_NS_SUFFIX=-provider

# Resource types whose recorded entries stand for an object only together with
# a recorded uid (data.uids): what policy-apply creates. cleanup refuses an
# entry of these types that has no uid, instead of matching it by name.
OWN_UID_REQUIRED=(inferencepolicies.kinference.buoyant.io)

# --- helpers ---

_OWN_LIB="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# own_namespaces <ns>: print the namespaces install creates for NAMESPACE=<ns>,
# NAMESPACE (which holds the record) first.
own_namespaces() { printf '%s\n' "$1" "$1$OWN_PROVIDER_NS_SUFFIX"; }

# own_helm_list <ctx> <scope>...: print `helm list <scope> -o json` covering
# releases in every status. Helm 3 needs -a for that (it hides pending and
# failed releases otherwise); Helm 4 lists every status and has no -a.
own_helm_list() {
  local ctx="$1" major all=()
  shift
  major="$(helm_major)" || exit 1
  if [ "$major" = 3 ]; then all=(-a); fi
  helm --kube-context "$ctx" list "$@" ${all[@]+"${all[@]}"} -o json
}

# _own_in <word> <list>...: true if <word> is one of <list>.
_own_in() {
  local w="$1" x
  shift
  for x in "$@"; do [ "$x" = "$w" ] && return 0; done
  return 1
}

# _own_recorded <entry> <entries>: true if <entry> is a line of <entries>.
_own_recorded() { grep -Fxq -- "$1" <<<"$2"; }

# _own_valid_entry <entry>: true if <entry> has one of the documented forms.
_own_valid_entry() {
  local seg='[a-z0-9]([-a-z0-9.]*[a-z0-9])?'
  [[ "$1" =~ ^helmrelease/$seg/$seg$ ]] && return 0
  [[ "$1" =~ ^helmrelease/ ]] && return 1
  [[ "$1" =~ ^(namespace|crd)/$seg$ ]] && return 0
  [[ "$1" =~ ^(namespace|crd)/ ]] && return 1
  [[ "$1" =~ ^$seg/$seg(/$seg)?$ ]]
}

# _own_read_cm <ctx> <ns>: print the record ConfigMap as JSON; nothing if it
# does not exist. Dies if it exists without the playground's label or entries.
_own_read_cm() {
  local ctx="$1" ns="$2" json
  json="$(kubectl --context "$ctx" get configmap "$OWN_RECORD_NAME" -n "$ns" --ignore-not-found -o json)" ||
    die "cannot read ConfigMap $OWN_RECORD_NAME in namespace $ns (context $ctx)"
  [ -n "$json" ] || return 0
  jq -e --arg m "$OWN_MANAGED_BY" '.metadata.labels["app.kubernetes.io/managed-by"] == $m' \
    >/dev/null 2>&1 <<<"$json" ||
    die "ConfigMap $OWN_RECORD_NAME in namespace $ns is not labelled app.kubernetes.io/managed-by=$OWN_MANAGED_BY; the playground did not write it. Use a dedicated cluster or remove it"
  jq -e '.data.entries | type == "string"' >/dev/null <<<"$json" ||
    die "ConfigMap $OWN_RECORD_NAME in namespace $ns has no data.entries"
  jq -e '(.data.uids // "") | type == "string"' >/dev/null <<<"$json" ||
    die "ConfigMap $OWN_RECORD_NAME in namespace $ns has a data.uids that is not text"
  jq -e '(.data.owners // "") | type == "string"' >/dev/null <<<"$json" ||
    die "ConfigMap $OWN_RECORD_NAME in namespace $ns has a data.owners that is not text"
  printf '%s\n' "$json"
}

# _own_read_record <ctx> <ns>: print the recorded entries, one per line; nothing
# if the ConfigMap does not exist.
_own_read_record() {
  local json
  json="$(_own_read_cm "$1" "$2")" || exit 1
  [ -n "$json" ] || return 0
  jq -r '.data.entries' <<<"$json" | grep -v '^$' || true
}

# _own_uid_of <entry> <uids>: print the uid recorded for <entry>; nothing if none.
_own_uid_of() {
  local e u
  while read -r e u; do
    if [ "$e" = "$1" ]; then printf '%s\n' "$u"; return 0; fi
  done <<<"$2"
}

# _own_uids_json <uids>: the "<entry> <uid>" lines as a JSON object.
_own_uids_json() {
  printf '%s\n' "$1" | jq -R 'split(" ")' | jq -sc 'map(select(length == 2) | {(.[0]): .[1]}) | add // {}'
}

# --- own_preflight ---

own_preflight() {
  local ctx="${1:-}" ns="${2:-}" rec json name rns chart crd group g conflicts=() c n e rows
  [ -n "$ctx" ] && [ -n "$ns" ] || die "usage: own_preflight <kube-context> <namespace>"
  rec="$(_own_read_record "$ctx" "$ns")" || exit 1

  while read -r n; do
    json="$(kubectl --context "$ctx" get namespace "$n" --ignore-not-found -o name)" ||
      die "cannot read namespace $n (context $ctx)"
    if [ -n "$json" ] && ! _own_recorded "namespace/$n" "$rec"; then
      conflicts+=("namespace/$n: exists and the playground did not create it")
    fi
  done <<<"$(own_namespaces "$ns")"

  json="$(own_helm_list "$ctx" -A)" || die "helm list failed (context $ctx)"
  jq -e 'type == "array"' >/dev/null 2>&1 <<<"$json" ||
    die "helm list -A -o json did not return a release list (context $ctx)"
  # Rows are captured before the loop: a failing $(...) after <<< would only
  # leave the loop with nothing to check.
  rows="$(jq -r '.[] | [.name, .namespace, .chart] | @tsv' <<<"$json")" ||
    die "cannot read the Helm release list (context $ctx)"
  while IFS=$'\t' read -r name rns chart; do
    [ -n "$name" ] || continue
    chart="${chart%-[0-9]*}" # the chart field is <chart>-<version>
    if _own_in "$chart" "${OWN_HELM_CHARTS[@]}" ||
      { [ "$rns" = "$ns" ] && _own_in "$name" "${OWN_HELM_CHARTS[@]}"; }; then
      _own_recorded "helmrelease/$rns/$name" "$rec" ||
        conflicts+=("helmrelease/$rns/$name: Helm release of chart $chart that the playground did not install")
    fi
  done <<<"$rows"

  json="$(kubectl --context "$ctx" get crd -o json)" || die "cannot list CRDs (context $ctx)"
  jq -e '.items | type == "array"' >/dev/null 2>&1 <<<"$json" ||
    die "kubectl get crd -o json did not return a CRD list (context $ctx)"
  rows="$(jq -r '.items[] | [.metadata.name, .spec.group] | @tsv' <<<"$json")" ||
    die "cannot read the CRD list (context $ctx)"
  while IFS=$'\t' read -r crd group; do
    [ -n "$crd" ] || continue
    for g in "${OWN_CRD_GROUPS[@]}"; do
      if [ "$group" = "$g" ] || [[ "$group" == *".$g" ]]; then
        _own_recorded "crd/$crd" "$rec" ||
          conflicts+=("crd/$crd: CRD in API group $group that the playground did not install")
        break
      fi
    done
  done <<<"$rows"

  for e in "${OWN_CLUSTER_OBJECTS[@]}"; do
    json="$(kubectl --context "$ctx" get "${e%%/*}" "${e#*/}" --ignore-not-found -o name)" ||
      die "cannot read $e (context $ctx)"
    if [ -n "$json" ] && ! _own_recorded "$e" "$rec"; then
      conflicts+=("$e: exists and the playground did not create it")
    fi
  done

  [ "${#conflicts[@]}" -eq 0 ] && return 0
  for c in "${conflicts[@]}"; do printf '  %s\n' "$c" >&2; done
  die "${#conflicts[@]} conflict(s) in context $ctx (listed above). The playground needs a dedicated, disposable cluster: it does not run next to another Kinference or gateway installation. Remove these objects or point KUBE_CONTEXT at another cluster"
}

# --- own_record ---

own_record() {
  local ctx="${1:-}" e rec bad=() added=0
  [ "$#" -ge 2 ] && [ -n "$ctx" ] || die "usage: own_record <kube-context> <entry>..."
  shift
  [ -n "${NAMESPACE:-}" ] || die "own_record: NAMESPACE is not set; call config_load first"
  for e in "$@"; do _own_valid_entry "$e" || bad+=("$e"); done
  [ "${#bad[@]}" -eq 0 ] || die "own_record: malformed entr(y/ies): ${bad[*]} (see the forms in lib/ownership.sh)"
  _own_load "$ctx"
  rec="$_OWN_REC"
  for e in "$@"; do
    _own_recorded "$e" "$rec" && continue
    if [ -n "$rec" ]; then rec+=$'\n'"$e"; else rec="$e"; fi
    added=1
  done
  # Everything already recorded: leave the ConfigMap untouched.
  [ "$added" = 1 ] || return 0
  _own_write "$ctx" "$rec" "$_OWN_UIDS" "$_OWN_OWNERS"
}

# own_record_uid <ctx> <entry> <uid>: record <entry> (if it is not yet) and the
# uid of the object the playground created for it, in one write.
own_record_uid() {
  local ctx="${1:-}" entry="${2:-}" uid="${3:-}" rec e u kept=""
  [ -n "$ctx" ] && [ -n "$entry" ] && [ -n "$uid" ] || die "usage: own_record_uid <kube-context> <entry> <uid>"
  [ -n "${NAMESPACE:-}" ] || die "own_record_uid: NAMESPACE is not set; call config_load first"
  _own_valid_entry "$entry" || die "own_record_uid: malformed entry: $entry (see the forms in lib/ownership.sh)"
  [[ "$uid" =~ ^[A-Za-z0-9-]+$ ]] || die "own_record_uid: '$uid' is not a Kubernetes uid"
  _own_load "$ctx"
  rec="$_OWN_REC"
  if ! _own_recorded "$entry" "$rec"; then
    if [ -n "$rec" ]; then rec+=$'\n'"$entry"; else rec="$entry"; fi
  fi
  while read -r e u; do
    if [ -n "$e" ] && [ "$e" != "$entry" ]; then kept+="$e $u"$'\n'; fi
  done <<<"$_OWN_UIDS"
  _own_write "$ctx" "$rec" "$kept$entry $uid" "$_OWN_OWNERS"
}

# _own_load <ctx>: read the record in NAMESPACE once into _OWN_REC (entries),
# _OWN_UIDS ("<entry> <uid>" lines) and _OWN_OWNERS ("<entry> <owner>" lines).
_own_load() {
  local json
  json="$(_own_read_cm "$1" "$NAMESPACE")" || exit 1
  _OWN_REC=""; _OWN_UIDS=""; _OWN_OWNERS=""
  [ -n "$json" ] || return 0
  _OWN_REC="$(jq -r '.data.entries' <<<"$json" | grep -v '^$' || true)"
  _OWN_UIDS="$(jq -r '.data.uids // ""' <<<"$json" | grep -v '^$' || true)"
  _OWN_OWNERS="$(jq -r '.data.owners // ""' <<<"$json" | grep -v '^$' || true)"
}

# _own_write <ctx> <entries> <uids> <owners>: write the record ConfigMap in
# NAMESPACE (data.uids and data.owners only when there are some).
_own_write() {
  local manifest
  manifest="$(jq -n --arg n "$OWN_RECORD_NAME" --arg ns "$NAMESPACE" --arg m "$OWN_MANAGED_BY" \
    --arg e "$2"$'\n' --arg u "$3" --arg o "${4:-}" '{apiVersion: "v1", kind: "ConfigMap",
      metadata: {name: $n, namespace: $ns, labels: {"app.kubernetes.io/managed-by": $m}},
      data: ({entries: $e} + (if $u == "" then {} else {uids: ($u + "\n")} end)
        + (if $o == "" then {} else {owners: ($o + "\n")} end))}')" ||
    die "own_record: cannot build the ConfigMap $OWN_RECORD_NAME"
  kubectl --context "$1" apply -f - >/dev/null <<<"$manifest" ||
    die "cannot write ConfigMap $OWN_RECORD_NAME in namespace $NAMESPACE (context $1); does the namespace exist?"
}

# shellcheck source=lib/ownership_owners.sh
source "$_OWN_LIB/ownership_owners.sh"
# shellcheck source=lib/ownership_cleanup.sh
source "$_OWN_LIB/ownership_cleanup.sh"
