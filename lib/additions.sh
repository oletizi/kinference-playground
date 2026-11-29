#!/usr/bin/env bash
# Per-demo additions: the simulators and worker sets a demo adds to the
# shared cluster, on top of the base install. Source this (after
# lib/common.sh, with config_load done and base/pins.env sourced for
# SIM_IMAGE); do not execute. lib/install.sh sources it.
#
#   additions_install <ctx> <demo-dir>
#       render each <demo-dir>/additions/*.yaml.tmpl in name order (with
#       NAMESPACE, SIM_IMAGE and PROVIDER_NAMESPACE) and apply it, recording
#       every object tagged with the demo's name (the directory's name);
#       append each worker set it adds to the pool's spec.destinations with a
#       JSON patch, recorded as pool-destination/<demo>/<workerset>; then
#       wait for the rollouts, the worker sets' Ready and the pool's
#       ResolvedRefs, each at the object's current generation (see below). Before changing anything it dies, naming them, if an
#       object exists unrecorded, is recorded by the base install or another
#       demo, or a worker set is already a destination no record accounts for.
#       Rerunning it changes nothing.
#   additions_remove <ctx> <demo-dir>
#       remove only what is recorded under the demo's tag: first its pool
#       destinations (a JSON patch that tests each one's kind and name before
#       removing it, highest index first, so a same-named destination of
#       another kind is never touched), then its objects, newest first; then
#       wait until the pods of its Deployments are gone (a terminating pod
#       still changes membership). Nothing recorded: a no-op.
#   additions_present <ctx> <demo-dir>
#       exit 0 only when every object the demo's additions/ renders is live
#       and recorded under its tag, each of its worker sets is a destination
#       of the pool exactly once and recorded as one, the worker sets are
#       Ready and the pool is ResolvedRefs, each at its current generation.
#       Otherwise prints what is missing,
#       one item per line on stderr, and returns 1.
#   additions_destinations <ctx>
#       print every recorded pool-destination/<demo>/<workerset> entry, in
#       record order (the base install renders them into the pool)
#
# Additions templates hold only objects in NAMESPACE. A Deployment's pods
# carry app.kubernetes.io/name=<deployment name>, as base/manifests/copy.yaml.tmpl's do.
# Every wait is bounded by INSTALL_WAIT_SECONDS (default 300). A condition
# counts only when it is True and its observedGeneration equals the object's
# metadata.generation, read after the change: the pool's ResolvedRefs is
# already True before a patch, so a True from the generation before says
# nothing about the new destinations (Kinference alpha.8 states
# observedGeneration on each condition of the pool and the worker sets).
#
# For the base install (lib/install.sh):
#   _add_base_pool_check <ctx>   die naming any live pool destination that is
#                                neither a base destination nor recorded
#   _add_pool_manifest <manifest> <ctx>
#                                the rendered base pool manifest with every
#                                recorded addition destination after the base ones

_ADD_LIB="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/ownership.sh
source "$_ADD_LIB/ownership.sh"
# shellcheck source=lib/install_steps.sh
source "$_ADD_LIB/install_steps.sh"

ADD_POOL=inference-pool
ADD_POOL_RES=inferencepools.kinference.buoyant.io
ADD_IWS_RES=inferenceworkersets.kinference.buoyant.io
# The base pool's destinations (base/manifests/pool.yaml.tmpl): these worker
# sets in NAMESPACE, and this provider in NAMESPACE's provider namespace.
ADD_BASE_WORKER_SETS=(copy-a copy-b)
ADD_BASE_PROVIDER=provider-standin
# Pause between reads while waiting for removed pods to go.
: "${ADDITIONS_POLL_SECONDS:=2}"

# _add_demo <demo-dir>: print the demo's name (the directory's name).
_add_demo() {
  local abs
  [ -n "${1:-}" ] || die "a demo directory argument is required"
  abs="$(cd "$1" 2>/dev/null && pwd)" || die "demo directory not found: $1"
  basename "$abs"
}

# _add_templates <demo-dir> <demo>: print the additions templates in name order.
_add_templates() {
  local f found=0
  for f in "$1"/additions/*.yaml.tmpl; do
    if [ -f "$f" ]; then printf '%s\n' "$f"; found=1; fi
  done
  [ "$found" = 1 ] || die "$2 has no additions (no $1/additions/*.yaml.tmpl)"
}

# _add_need <ctx>: check what every additions function needs.
_add_need() {
  [ -n "${1:-}" ] || die "a kube-context argument is required"
  [ -n "${NAMESPACE:-}" ] || die "NAMESPACE is not set; call config_load first"
  need kubectl jq
}

# _add_render <file>: the rendered template; dies if it names a namespace
# other than NAMESPACE.
_add_render() {
  local out bad
  out="$(_inst_render "$1" NAMESPACE SIM_IMAGE PROVIDER_NAMESPACE)" || exit 1
  bad="$(awk -v ns="$NAMESPACE" '/^  namespace:/ && $2 != ns { print $2 }' <<<"$out" | sort -u | tr '\n' ' ')"
  [ -z "$bad" ] || die "$1 puts objects in namespace(s) ${bad% }; additions hold only objects in NAMESPACE ($NAMESPACE)"
  printf '%s\n' "$out"
}

# _add_entries <ctx> <manifest>: the record entries for the manifest's
# objects, from a client-side dry-run apply (which changes nothing).
_add_entries() {
  local out crds line
  out="$(kubectl --context "$1" apply --dry-run=client -f - -o name <<<"$2")" ||
    die "kubectl could not read an additions manifest (context $1)"
  [ -n "$out" ] || die "an additions manifest holds no objects"
  crds="$(kubectl --context "$1" get crd -o json)" || die "cannot list CRDs (context $1)"
  while read -r line; do
    if [ -n "$line" ]; then _inst_entry "$NAMESPACE" "$line" "$crds" || exit 1; fi
  done <<<"$out"
}

# _add_all_entries <ctx> <demo-dir> <demo>: the entries of every template.
_add_all_entries() {
  local f r tmpls
  tmpls="$(_add_templates "$2" "$3")" || exit 1
  while read -r f; do
    r="$(_add_render "$f")" || exit 1
    _add_entries "$1" "$r" || exit 1
  done <<<"$tmpls"
}

# _add_live <ctx> <entry>: true if the object an entry names exists.
_add_live() {
  local res="${2%%/*}" rest="${2#*/}" out
  if [[ "$rest" == */* ]]; then
    out="$(kubectl --context "$1" get "$res" "${rest#*/}" -n "${rest%%/*}" --ignore-not-found -o name)"
  else
    out="$(kubectl --context "$1" get "$res" "$rest" --ignore-not-found -o name)"
  fi || die "cannot read $2 (context $1)"
  [ -n "$out" ]
}

# _add_pool <ctx>: the pool as JSON; nothing if it does not exist.
_add_pool() {
  kubectl --context "$1" get "$ADD_POOL_RES" "$ADD_POOL" -n "$NAMESPACE" --ignore-not-found -o json ||
    die "cannot read pool $ADD_POOL in namespace $NAMESPACE (context $1)"
}

# _add_dest_count <pool-json> <workerset>: how often the worker set is a destination.
_add_dest_count() {
  jq --arg w "$2" --arg ns "$NAMESPACE" '[.spec.destinations[]?
    | select(.kind == "InferenceWorkerSet" and .name == $w and ((.namespace // $ns) == $ns))] | length' <<<"$1" ||
    die "cannot read the destinations of pool $ADD_POOL"
}

# _add_condition <ctx> <res> <name> <condition>: "absent" if the object
# does not exist, else "<status> <observedGeneration> <generation>": the
# condition's status ("not-reported" if it has none), the generation it was
# observed at ("none" if not stated) and the object's metadata.generation.
_add_condition() {
  local json
  json="$(kubectl --context "$1" get "$2" "$3" -n "$NAMESPACE" --ignore-not-found -o json)" ||
    die "cannot read $2/$3 in namespace $NAMESPACE (context $1)"
  [ -n "$json" ] || { echo absent; return 0; }
  jq -r --arg c "$4" '([.status.conditions[]? | select(.type == $c)][0] // {}) as $x
    | "\($x.status // "not-reported") \($x.observedGeneration // "none") \(.metadata.generation // "none")"' <<<"$json" ||
    die "cannot read the conditions of $2/$3 in namespace $NAMESPACE"
}

# _add_stale <noun> <condition> <state>: nothing when <state> (from
# _add_condition) is True at the object's current generation; else why not.
# A condition is current only when its observedGeneration equals the
# object's metadata.generation: after a change, a True condition from
# before it says nothing about the change.
_add_stale() {
  local st og g
  read -r st og g <<<"$3"
  if [ "$st" = absent ]; then echo "$2 cannot be read: not found"; return 0; fi
  if [ "$st" = True ] && [ "$og" != none ] && [ "$og" = "$g" ]; then return 0; fi
  echo "$2 is $st at observedGeneration $og, but the $1 is at generation $g"
}

# _add_wait_current <ctx> <res> <name> <condition> <noun>: wait, bounded by
# INSTALL_WAIT_SECONDS, until the condition is True at the object's current
# generation (read fresh each time, so a change made just before counts);
# die naming the object, its generation and the observed generation.
_add_wait_current() {
  local t end state why
  t="$(_inst_timeout)"; end=$((SECONDS + t))
  while :; do
    state="$(_add_condition "$1" "$2" "$3" "$4")" || exit 1
    why="$(_add_stale "$5" "$4" "$state")"
    if [ -z "$why" ]; then log "$2/$3: $4 (generation ${state##* })"; return 0; fi
    if [ "$SECONDS" -ge "$end" ]; then
      die "$2/$3 in namespace $NAMESPACE did not report $4 at its current generation within ${t}s: $why (context $1); see: kubectl --context $1 -n $NAMESPACE get $2 $3 -o yaml"
    fi
    sleep "$ADDITIONS_POLL_SECONDS"
  done
}

additions_install() {
  local ctx="${1:-}" dir="${2:-}" demo PROVIDER_NAMESPACE tmpls f r pool all e have ws n patch="[]"
  local conflicts=() wss=() deps=()
  [ "$#" -eq 2 ] || die "usage: additions_install <kube-context> <demo-dir>"
  _add_need "$ctx"
  PROVIDER_NAMESPACE="$NAMESPACE$OWN_PROVIDER_NS_SUFFIX"
  demo="$(_add_demo "$dir")" || exit 1
  tmpls="$(_add_templates "$dir" "$demo")" || exit 1
  pool="$(_add_pool "$ctx")" || exit 1
  [ -n "$pool" ] || die "pool $ADD_POOL not found in namespace $NAMESPACE (context $ctx); install the base first: just demo $demo install"
  all="$(_add_all_entries "$ctx" "$dir" "$demo")" || exit 1

  _own_load "$ctx"
  while read -r e; do
    [ -n "$e" ] || continue
    if _own_recorded "$e" "$_OWN_REC"; then
      have="$(_own_owner_of "$e" "$_OWN_OWNERS")"
      if [ -z "$have" ]; then conflicts+=("$e is recorded by the base install")
      elif [ "$have" != "$demo" ]; then conflicts+=("$e is recorded for $have"); fi
    elif _add_live "$ctx" "$e"; then
      conflicts+=("$e exists and the playground did not record it")
    fi
    case "$e" in
      "$ADD_IWS_RES/$NAMESPACE/"*) wss+=("${e##*/}") ;;
      "deployments.apps/$NAMESPACE/"*) deps+=("${e##*/}") ;;
    esac
  done <<<"$all"
  for ws in ${wss[@]+"${wss[@]}"}; do
    n="$(_add_dest_count "$pool" "$ws")" || exit 1
    if [ "$n" -gt 1 ]; then conflicts+=("worker set $ws is a destination of pool $ADD_POOL $n times")
    elif [ "$n" = 1 ] && ! _own_recorded "pool-destination/$demo/$ws" "$_OWN_REC"; then
      conflicts+=("worker set $ws is already a destination of pool $ADD_POOL, and no record says $demo added it")
    fi
  done
  if [ "${#conflicts[@]}" -gt 0 ]; then
    for e in "${conflicts[@]}"; do printf '  %s\n' "$e" >&2; done
    die "${#conflicts[@]} conflict(s) for $demo's additions (listed above); nothing was changed"
  fi

  while read -r f; do
    r="$(_add_render "$f")" || exit 1
    printf '%s\n' "$r" | _inst_apply "$ctx" "$NAMESPACE" "$demo additions $(basename "$f")" "" "$demo" || exit 1
  done <<<"$tmpls"

  pool="$(_add_pool "$ctx")" || exit 1
  for ws in ${wss[@]+"${wss[@]}"}; do
    # Recorded before the patch: a destination the pool holds is never unrecorded.
    own_record_owned "$ctx" "$demo" "pool-destination/$demo/$ws"
    n="$(_add_dest_count "$pool" "$ws")" || exit 1
    if [ "$n" = 0 ]; then
      patch="$(jq -c --arg w "$ws" '. + [{op: "add", path: "/spec/destinations/-", value: {kind: "InferenceWorkerSet", name: $w}}]' <<<"$patch")" ||
        die "cannot build the pool patch"
    fi
  done
  if [ "$patch" != "[]" ]; then
    kubectl --context "$ctx" patch "$ADD_POOL_RES" "$ADD_POOL" -n "$NAMESPACE" --type json -p "$patch" > /dev/null ||
      die "cannot add $demo's worker sets to pool $ADD_POOL's destinations (context $ctx)"
    log "added to pool $ADD_POOL's destinations: $(jq -r '[.[].value.name] | join(", ")' <<<"$patch")"
  fi

  for e in ${deps[@]+"${deps[@]}"}; do _inst_rollout "$ctx" "$NAMESPACE" "$e"; done
  for ws in ${wss[@]+"${wss[@]}"}; do _add_wait_current "$ctx" "$ADD_IWS_RES" "$ws" Ready "worker set"; done
  _add_wait_current "$ctx" "$ADD_POOL_RES" "$ADD_POOL" ResolvedRefs pool
  log "installed $demo's additions (context $ctx, namespace $NAMESPACE)"
}

# _add_pods_gone <ctx> <deployment>: wait, bounded, until no pod of the
# Deployment is left (terminating pods included).
_add_pods_gone() {
  local t end json n
  t="$(_inst_timeout)"; end=$((SECONDS + t))
  while :; do
    json="$(kubectl --context "$1" get pods -n "$NAMESPACE" -l "app.kubernetes.io/name=$2" -o json)" ||
      die "cannot list the pods of $2 in namespace $NAMESPACE (context $1)"
    n="$(jq '.items | length' <<<"$json")" || die "cannot read the pods of $2"
    [ "$n" = 0 ] && return 0
    if [ "$SECONDS" -ge "$end" ]; then
      die "the pods of $2 in namespace $NAMESPACE were not gone within ${t}s (context $1); see: kubectl --context $1 -n $NAMESPACE get pods -l app.kubernetes.io/name=$2"
    fi
    sleep "$ADDITIONS_POLL_SECONDS"
  done
}

additions_remove() {
  local ctx="${1:-}" dir="${2:-}" demo owned e pool patch res rest i
  local dests=() objects=() deps=()
  [ "$#" -eq 2 ] || die "usage: additions_remove <kube-context> <demo-dir>"
  _add_need "$ctx"
  demo="$(_add_demo "$dir")" || exit 1
  owned="$(own_owned "$ctx" "$demo")" || exit 1
  if [ -z "$owned" ]; then
    log "nothing recorded for $demo; nothing to remove"
    return 0
  fi
  while read -r e; do
    case "$e" in
      "pool-destination/$demo/"*) dests+=("${e##*/}") ;;
      *) objects+=("$e") ;;
    esac
  done <<<"$owned"

  if [ "${#dests[@]}" -gt 0 ]; then
    pool="$(_add_pool "$ctx")" || exit 1
    if [ -n "$pool" ]; then
      patch="$(jq -c --arg ns "$NAMESPACE" --args '[(.spec.destinations // []) | to_entries[]
        | select(.value.kind == "InferenceWorkerSet" and ((.value.namespace // $ns) == $ns)
            and (.value.name as $n | any($ARGS.positional[]; . == $n)))]
        | sort_by(-.key)
        | map({op: "test", path: "/spec/destinations/\(.key)/kind", value: .value.kind},
              {op: "test", path: "/spec/destinations/\(.key)/name", value: .value.name},
              {op: "remove", path: "/spec/destinations/\(.key)"})' "${dests[@]}" <<<"$pool")" ||
        die "cannot build the pool patch"
      if [ "$patch" != "[]" ]; then
        kubectl --context "$ctx" patch "$ADD_POOL_RES" "$ADD_POOL" -n "$NAMESPACE" --type json -p "$patch" > /dev/null ||
          die "cannot remove $demo's worker sets from pool $ADD_POOL's destinations (context $ctx); nothing else was removed"
        log "removed from pool $ADD_POOL's destinations: ${dests[*]}"
        _add_wait_current "$ctx" "$ADD_POOL_RES" "$ADD_POOL" ResolvedRefs pool
      fi
    fi
    for i in "${!dests[@]}"; do dests[i]="pool-destination/$demo/${dests[i]}"; done
    own_forget "$ctx" "${dests[@]}"
  fi

  for ((i = ${#objects[@]} - 1; i >= 0; i--)); do
    e="${objects[$i]}"; res="${e%%/*}"; rest="${e#*/}"
    if [[ "$rest" == */* ]]; then
      kubectl --context "$ctx" delete "$res" "${rest#*/}" -n "${rest%%/*}" --ignore-not-found --wait=true
    else
      kubectl --context "$ctx" delete "$res" "$rest" --ignore-not-found --wait=true
    fi > /dev/null || die "cannot delete $e (context $ctx); what is still recorded for $demo stays recorded"
    if [ "$res" = deployments.apps ]; then deps+=("${e##*/}"); fi
  done
  for e in ${deps[@]+"${deps[@]}"}; do _add_pods_gone "$ctx" "$e"; done
  if [ "${#objects[@]}" -gt 0 ]; then own_forget "$ctx" "${objects[@]}"; fi
  log "removed $demo's additions (context $ctx, namespace $NAMESPACE)"
}

additions_present() {
  local ctx="${1:-}" dir="${2:-}" demo PROVIDER_NAMESPACE all pool e ws n s why missing=()
  [ "$#" -eq 2 ] || die "usage: additions_present <kube-context> <demo-dir>"
  _add_need "$ctx"
  # shellcheck disable=SC2034 # read by _inst_render, through _add_all_entries
  PROVIDER_NAMESPACE="$NAMESPACE$OWN_PROVIDER_NS_SUFFIX"
  demo="$(_add_demo "$dir")" || exit 1
  all="$(_add_all_entries "$ctx" "$dir" "$demo")" || exit 1
  pool="$(_add_pool "$ctx")" || exit 1
  _own_load "$ctx"
  while read -r e; do
    [ -n "$e" ] || continue
    if ! _own_recorded "$e" "$_OWN_REC" || [ "$(_own_owner_of "$e" "$_OWN_OWNERS")" != "$demo" ]; then
      missing+=("$e: not recorded for $demo")
    fi
    _add_live "$ctx" "$e" || missing+=("$e: not in the cluster")
    case "$e" in "$ADD_IWS_RES/$NAMESPACE/"*) ;; *) continue ;; esac
    ws="${e##*/}"
    _own_recorded "pool-destination/$demo/$ws" "$_OWN_REC" ||
      missing+=("pool-destination/$demo/$ws: not recorded")
    if [ -n "$pool" ]; then
      n="$(_add_dest_count "$pool" "$ws")" || exit 1
      if [ "$n" = 0 ]; then missing+=("worker set $ws: not a destination of pool $ADD_POOL")
      elif [ "$n" -gt 1 ]; then missing+=("worker set $ws: a destination of pool $ADD_POOL $n times, not once"); fi
    fi
    # An absent worker set is already named above ("not in the cluster").
    s="$(_add_condition "$ctx" "$ADD_IWS_RES" "$ws" Ready)" || exit 1
    if [ "$s" != absent ]; then
      why="$(_add_stale "worker set" Ready "$s")"
      [ -z "$why" ] || missing+=("worker set $ws: $why")
    fi
  done <<<"$all"
  if [ -z "$pool" ]; then
    missing+=("pool $ADD_POOL: not found in namespace $NAMESPACE")
  else
    s="$(_add_condition "$ctx" "$ADD_POOL_RES" "$ADD_POOL" ResolvedRefs)" || exit 1
    why="$(_add_stale pool ResolvedRefs "$s")"
    [ -z "$why" ] || missing+=("pool $ADD_POOL: $why")
  fi
  [ "${#missing[@]}" -eq 0 ] && return 0
  for e in "${missing[@]}"; do printf '%s\n' "$e" >&2; done
  return 1
}

additions_destinations() {
  local ctx="${1:-}"
  [ "$#" -eq 1 ] || die "usage: additions_destinations <kube-context>"
  _add_need "$ctx"
  _own_load "$ctx"
  grep '^pool-destination/' <<<"$_OWN_REC" || true
}

# _add_base_dest <destination-json>: true if it is one of the base pool's.
_add_base_dest() {
  jq -e --arg ns "$NAMESPACE" --arg pns "$NAMESPACE$OWN_PROVIDER_NS_SUFFIX" --arg p "$ADD_BASE_PROVIDER" \
    --args '(.kind == "InferenceWorkerSet" and ((.namespace // $ns) == $ns) and (.name as $n | any($ARGS.positional[]; . == $n)))
      or (.kind == "InferenceProvider" and .name == $p and .namespace == $pns)' \
    "${ADD_BASE_WORKER_SETS[@]}" <<<"$1" > /dev/null
}

_add_base_pool_check() {
  local ctx="$1" pool rows d rec conflicts=()
  # A cluster without Kinference's CRDs yet (a first install) has no pool.
  d="$(kubectl --context "$ctx" get crd "$ADD_POOL_RES" --ignore-not-found -o name)" ||
    die "cannot read CRD $ADD_POOL_RES (context $ctx)"
  [ -n "$d" ] || return 0
  pool="$(_add_pool "$ctx")" || exit 1
  [ -n "$pool" ] || return 0
  rows="$(jq -c '.spec.destinations[]?' <<<"$pool")" || die "cannot read the destinations of pool $ADD_POOL"
  rec="$(additions_destinations "$ctx")" || exit 1
  while read -r d; do
    [ -n "$d" ] || continue
    _add_base_dest "$d" && continue
    if jq -e --arg ns "$NAMESPACE" '.kind == "InferenceWorkerSet" and ((.namespace // $ns) == $ns)' <<<"$d" > /dev/null &&
      grep -q "^pool-destination/[^/]*/$(jq -r .name <<<"$d")\$" <<<"$rec"; then
      continue
    fi
    conflicts+=("$(jq -r '"\(.kind)/\(.name)\(if .namespace then " (namespace \(.namespace))" else "" end)"' <<<"$d")")
  done <<<"$rows"
  [ "${#conflicts[@]}" -eq 0 ] && return 0
  for d in "${conflicts[@]}"; do printf '  %s\n' "$d" >&2; done
  die "pool $ADD_POOL in namespace $NAMESPACE has ${#conflicts[@]} destination(s) (listed above) that are neither the base install's nor recorded by a demo's additions; the install neither adopts nor drops them. Remove them from the pool (kubectl --context $ctx -n $NAMESPACE edit $ADD_POOL_RES $ADD_POOL), then install again"
}

_add_pool_manifest() {
  local manifest="$1" ctx="$2" anchor line recs e out="" found=0
  anchor="    - {kind: InferenceProvider, name: $ADD_BASE_PROVIDER, namespace: $NAMESPACE$OWN_PROVIDER_NS_SUFFIX}"
  recs="$(additions_destinations "$ctx")" || exit 1
  while IFS= read -r line; do
    out+="$line"$'\n'
    [ "$line" = "$anchor" ] || continue
    found=$((found + 1))
    while read -r e; do
      if [ -n "$e" ]; then out+="    - {kind: InferenceWorkerSet, name: ${e##*/}}"$'\n'; fi
    done <<<"$recs"
  done <<<"$manifest"
  [ "$found" = 1 ] || die "the base pool manifest has $found lines '$anchor', not one; cannot add the demos' destinations after it"
  printf '%s' "$out"
}
