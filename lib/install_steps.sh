#!/usr/bin/env bash
# Install steps used by lib/install.sh: render a manifest, apply it and record
# what it created, install a Helm release and record it, and bounded waits.
# Sourced by lib/install.sh (source that file, not this one); do not execute.
#
# Every step records what it created in the ownership record (own_record in
# lib/ownership.sh) as soon as kubectl or helm reports it, so that cleanup can
# find it, and every wait is bounded by INSTALL_WAIT_SECONDS (default 300) and
# dies naming what it waited for.

INSTALL_FIELD_MANAGER=kinference-playground

_inst_timeout() { printf '%s\n' "${INSTALL_WAIT_SECONDS:-300}"; }

# _inst_render <file> <VAR>...: print <file> with each ${VAR} replaced by the
# value of the shell variable VAR. Dies if a placeholder is left unfilled.
_inst_render() {
  local file="$1" content v pat val out left
  shift
  [ -f "$file" ] || die "manifest not found: $file"
  content="$(cat "$file")"
  for v in "$@"; do
    [ -n "${!v:-}" ] || die "cannot render $file: $v is not set"
    pat='${'"$v"'}'; val="${!v}"; out=""
    # Literal replacement that behaves the same in bash 3.2 and 5 (no
    # pattern or '&' interpretation of the value).
    while [[ "$content" == *"$pat"* ]]; do
      out+="${content%%"$pat"*}$val"
      content="${content#*"$pat"}"
    done
    content="$out$content"
  done
  left="$(grep -o '\${[A-Za-z_][A-Za-z0-9_]*}' <<<"$content" | sort -u | tr '\n' ' ' || true)"
  [ -z "$left" ] || die "cannot render $file: no value for ${left% }"
  printf '%s\n' "$content"
}

# _inst_builtin <kind.group>: print "<resource> <scope>" for the built-in kinds
# the playground applies (scope n: namespaced, c: cluster-scoped).
_inst_builtin() {
  case "$1" in
    namespace) echo "namespace c" ;;
    service) echo "services n" ;;
    deployment.apps) echo "deployments.apps n" ;;
    customresourcedefinition.apiextensions.k8s.io) echo "crd c" ;;
    validatingadmissionpolicy.admissionregistration.k8s.io)
      echo "validatingadmissionpolicies.admissionregistration.k8s.io c" ;;
    validatingadmissionpolicybinding.admissionregistration.k8s.io)
      echo "validatingadmissionpolicybindings.admissionregistration.k8s.io c" ;;
    *) return 1 ;;
  esac
}

# _inst_entry <ns> <kubectl-name> <crd-json>: print the ownership record entry
# for one line of `kubectl apply -o name` output (<kind.group>/<name>) applied
# into namespace <ns> (empty for cluster-scoped manifests).
_inst_entry() {
  local ns="$1" line="$2" crds="$3" key name found res scope
  key="${line%%/*}"; name="${line#*/}"
  if found="$(_inst_builtin "$key")"; then
    res="${found% *}"; scope="${found#* }"
  else
    found="$(jq -r --arg k "$key" '.items[]
      | select(((.spec.names.kind | ascii_downcase) + "." + .spec.group) == $k)
      | "\(.metadata.name) \(if .spec.scope == "Namespaced" then "n" else "c" end)"' <<<"$crds")" ||
      die "cannot read the CRD list"
    [ -n "$found" ] || die "no resource name known for $key (from '$line'); add it to _inst_builtin in lib/install_steps.sh"
    res="${found% *}"; scope="${found#* }"
  fi
  case "$res" in
    namespace|crd) printf '%s/%s\n' "$res" "$name"; return 0 ;;
  esac
  if [ "$scope" = n ]; then
    [ -n "$ns" ] || die "$line is namespaced but was applied without a namespace"
    printf '%s/%s/%s\n' "$res" "$ns" "$name"
  else
    printf '%s/%s\n' "$res" "$name"
  fi
}

# _inst_apply <ctx> <ns> <what> [<mode>] [<owner>]: apply the manifest on
# stdin and record every object kubectl reports, also when the apply fails
# part way. <ns> is the namespace of every namespaced object in it (empty if
# none). <mode>: empty (client-side), server-side or server-dry-run. With
# <owner>, the entries are recorded tagged with that demo (own_record_owned).
_inst_apply() {
  local ctx="$1" ns="$2" what="$3" mode="${4:-}" owner="${5:-}" out rc=0 crds line e entries=()
  local args=(apply -f - -o name)
  case "$mode" in
    server-side) args=(apply --server-side "--field-manager=$INSTALL_FIELD_MANAGER" -f - -o name) ;;
    # Changes nothing; reports the objects so they can be recorded.
    server-dry-run) args=(apply --server-side "--field-manager=$INSTALL_FIELD_MANAGER" --dry-run=server -f - -o name) ;;
  esac
  out="$(kubectl --context "$ctx" "${args[@]}")" || rc=$?
  if [ -n "$out" ]; then
    crds="$(kubectl --context "$ctx" get crd -o json)" || die "cannot list CRDs (context $ctx)"
    while read -r line; do
      [ -n "$line" ] || continue
      e="$(_inst_entry "$ns" "$line" "$crds")" || exit 1
      entries+=("$e")
    done <<<"$out"
    if [ -n "$owner" ]; then own_record_owned "$ctx" "$owner" "${entries[@]}"; else own_record "$ctx" "${entries[@]}"; fi
  fi
  [ "$rc" -eq 0 ] || die "kubectl apply of $what failed (context $ctx)"
  [ -n "$out" ] || die "kubectl apply of $what reported no objects (context $ctx)"
  log "applied $what"
}

# _inst_namespace <ctx> <name>: create (or keep) a playground namespace.
_inst_namespace() {
  jq -n --arg n "$2" --arg m "$OWN_MANAGED_BY" \
    '{apiVersion: "v1", kind: "Namespace",
      metadata: {name: $n, labels: {"app.kubernetes.io/managed-by": $m}}}' |
    _inst_apply "$1" "" "namespace $2" || exit 1
}

# _inst_gateway_api <ctx> <state-dir>: download (once) and verify the pinned
# Gateway API standard-install.yaml, then apply it server-side (its CRDs are
# too large for a client-side apply).
_inst_gateway_api() {
  local ctx="$1" dir="$2/gateway-api" file url tmp got rc
  file="$dir/standard-install-v$GWAPI_VERSION.yaml"
  url="https://github.com/kubernetes-sigs/gateway-api/releases/download/v$GWAPI_VERSION/standard-install.yaml"
  if [ ! -f "$file" ] || [ "$(_sha256_of "$file")" != "$GWAPI_STANDARD_INSTALL_SHA256" ]; then
    mkdir -p "$dir"
    tmp="$file.download"
    curl -fsSL --retry 3 -o "$tmp" "$url" || { rm -f "$tmp"; die "download failed: $url"; }
    got="$(_sha256_of "$tmp")"
    if [ "$got" != "$GWAPI_STANDARD_INSTALL_SHA256" ]; then
      rm -f "$tmp"
      die "Gateway API standard-install.yaml checksum mismatch: downloaded $got, pins.env pins $GWAPI_STANDARD_INSTALL_SHA256"
    fi
    mv "$tmp" "$file"
  fi
  # A repeated server-side apply of identical content still rewrites one
  # object's managed fields, so apply only when kubectl diff finds a change
  # (exit 0: none, 1: some, other: error).
  rc=0
  kubectl --context "$ctx" diff --server-side "--field-manager=$INSTALL_FIELD_MANAGER" -f - <"$file" >/dev/null || rc=$?
  case "$rc" in
    0) _inst_apply "$ctx" "" "Gateway API v$GWAPI_VERSION standard-install.yaml (already applied; unchanged)" \
         server-dry-run <"$file" ;;
    1) _inst_apply "$ctx" "" "Gateway API v$GWAPI_VERSION standard-install.yaml" server-side <"$file" ;;
    *) die "kubectl diff of the Gateway API standard-install.yaml failed (context $ctx)" ;;
  esac
}

# _inst_helm <ctx> <ns> <chart> <repo> <version> [<values-file>]: install the
# chart as a release named after it, then record the release and every CRD it
# installed. A release already deployed by the playground with this chart
# version and these values is left alone, so a rerun changes nothing.
_inst_helm() {
  local ctx="$1" ns="$2" chart="$3" repo="$4" version="$5" values="${6:-}" sha=none desc json vals=()
  local crds entries=() c last names
  if [ -n "$values" ]; then
    [ -f "$values" ] || die "values file not found: $values"
    sha="$(_sha256_of "$values")" || die "cannot compute the sha256 of $values"
    vals=(-f "$values")
  fi
  desc="kinference-playground $chart-$version values-sha256 $sha"
  json="$(own_helm_list "$ctx" -n "$ns")" || die "helm list -n $ns failed (context $ctx)"
  jq -e 'type == "array"' >/dev/null 2>&1 <<<"$json" ||
    die "helm list -n $ns -o json did not return a release list (context $ctx)"
  if jq -e --arg n "$chart" 'any(.[]; .name == $n)' >/dev/null <<<"$json"; then
    json="$(helm --kube-context "$ctx" history "$chart" -n "$ns" --max 1 -o json)" ||
      die "helm history $chart -n $ns failed (context $ctx)"
    jq -e 'type == "array"' >/dev/null 2>&1 <<<"$json" ||
      die "helm history $chart -n $ns -o json did not return a revision list (context $ctx)"
  else
    json='[]'
  fi
  if jq -e --arg c "$chart-$version" --arg d "$desc" \
    'length == 1 and .[0].status == "deployed" and .[0].chart == $c and .[0].description == $d' \
    >/dev/null <<<"$json"; then
    log "Helm release $chart ($chart-$version) is already installed; unchanged"
  else
    if [ "$(jq 'length' <<<"$json")" -gt 0 ]; then
      last="$(jq -r '.[0] | "status \(.status), chart \(.chart), description \"\(.description)\""' <<<"$json")"
      log "upgrading Helm release $chart to $chart-$version: its last revision is not the playground's ($last)"
    fi
    helm --kube-context "$ctx" upgrade --install "$chart" "$repo/$chart" -n "$ns" --version "$version" \
      --description "$desc" ${vals[@]+"${vals[@]}"} --wait --timeout "$(_inst_timeout)s" ||
      die "helm install of release $chart ($repo/$chart $version) in namespace $ns failed or was not ready within $(_inst_timeout)s (context $ctx)"
    log "installed Helm release $chart ($chart-$version)"
  fi
  # The release first, so a failure below still leaves it recorded.
  own_record "$ctx" "helmrelease/$ns/$chart"
  crds="$(kubectl --context "$ctx" get crd -o json)" ||
    die "cannot list CRDs (context $ctx); cannot record the CRDs of release $chart"
  jq -e '.items | type == "array"' >/dev/null 2>&1 <<<"$crds" ||
    die "kubectl get crd -o json did not return a CRD list (context $ctx); cannot record the CRDs of release $chart"
  # Captured, not read from <<<"$(...)": a failure must stop the install, not
  # leave this release's CRDs unrecorded.
  names="$(jq -r --arg r "$chart" --arg ns "$ns" '.items[]
    | select(.metadata.annotations["meta.helm.sh/release-name"] == $r
        and .metadata.annotations["meta.helm.sh/release-namespace"] == $ns) | .metadata.name' <<<"$crds")" ||
    die "cannot read the CRD list (context $ctx)"
  while read -r c; do
    if [ -n "$c" ]; then entries+=("crd/$c"); fi
  done <<<"$names"
  if [ "${#entries[@]}" -gt 0 ]; then own_record "$ctx" "${entries[@]}"; fi
}

# _inst_wait <ctx> <ns> <resource/name> <condition>: wait, bounded, for a
# condition; die naming the resource if it is not reported in time.
_inst_wait() {
  local t
  t="$(_inst_timeout)"
  kubectl --context "$1" wait --for="condition=$4" "$3" -n "$2" --timeout="${t}s" >/dev/null ||
    die "$3 in namespace $2 did not report $4 within ${t}s (context $1); see: kubectl --context $1 -n $2 describe $3"
  log "$3: $4"
}

# _inst_rollout <ctx> <ns> <deployment-name>: wait, bounded, for a rollout.
_inst_rollout() {
  local t
  t="$(_inst_timeout)"
  kubectl --context "$1" rollout status "deployment/$3" -n "$2" --timeout="${t}s" >/dev/null ||
    die "deployment/$3 in namespace $2 was not ready within ${t}s (context $1); see: kubectl --context $1 -n $2 describe deployment/$3"
  log "deployment/$3: ready"
}
