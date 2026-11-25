#!/usr/bin/env bash
# Whether a policy is in effect on the pool. Sourced by lib/policy.sh (source
# that file, not this one); do not execute.
#
#   policy_in_effect <ctx> [name]
#       Reports on policy <name>, or, without a name, on the policy the
#       pool's spec.policyRef names (the cluster's own answer to "which
#       policy is in effect"). Prints:
#         name=<name>          (name=none: no name given and no policyRef)
#         found=yes|no         whether the InferencePolicy exists
#         spec_sha256=<hash>   sha256 of its spec as sorted compact JSON
#                              (none when not found)
#         attached=yes|no      the pool's spec.policyRef is
#                              {group: kinference.buoyant.io,
#                              kind: InferencePolicy, name: <name>}
#         adopted=yes|no       Kinference accepted this version for the pool:
#                              condition Accepted is True, its
#                              observedGeneration equals metadata.generation,
#                              and status.referencedBy lists the pool
#       A policy is in effect only when attached=yes and adopted=yes. The
#       pinned release reports all of these fields; anything else is "no".
#       Reads only. A missing policy is reported (found=no), not an error.

POLICY_GROUP=kinference.buoyant.io

# _policy_read_pool <ctx>: print the pool as JSON; die if it cannot be read.
_policy_read_pool() {
  kubectl --context "$1" get "$POLICY_POOL_RES" "$POLICY_POOL" -n "$NAMESPACE" -o json ||
    die "cannot read pool $POLICY_POOL in namespace $NAMESPACE (context $1)"
}

# _policy_ref_name <pool-json>: print the name the pool's policyRef gives an
# InferencePolicy of this API group; nothing if it names none.
_policy_ref_name() {
  jq -r --arg g "$POLICY_GROUP" '.spec.policyRef // {}
    | if .group == $g and .kind == "InferencePolicy" then (.name // "") else "" end' <<<"$1"
}

# _policy_ref_raw <pool-json>: print the pool's policyRef as group/kind/name,
# or nothing if it has none.
_policy_ref_raw() {
  jq -r '.spec.policyRef // empty | "\(.group // "")/\(.kind // "")/\(.name // "")"' <<<"$1"
}

# _policy_sha256: print the sha256 of standard input.
_policy_sha256() {
  local sum
  if command -v sha256sum >/dev/null 2>&1; then sum="$(sha256sum)" || return 1
  else sum="$(shasum -a 256)" || return 1; fi
  printf '%s\n' "${sum%% *}"
}

policy_in_effect() {
  local ctx="${1:-}" name="${2:-}" pol pool ref sha attached=no adopted=no
  [ -n "$ctx" ] || die "usage: policy_in_effect <kube-context> [policy-name]"
  _policy_need_ns policy_in_effect
  pool="$(_policy_read_pool "$ctx")" || exit 1
  ref="$(_policy_ref_name "$pool")" || die "cannot read spec.policyRef of pool $POLICY_POOL"
  [ -n "$name" ] || name="$ref"
  if [ -z "$name" ]; then
    printf 'name=none\nattached=no\nadopted=no\n'
    return 0
  fi
  pol="$(kubectl --context "$ctx" get "$POLICY_RES" "$name" -n "$NAMESPACE" --ignore-not-found -o json)" ||
    die "cannot read InferencePolicy $name in namespace $NAMESPACE (context $ctx)"
  if [ "$ref" = "$name" ]; then attached=yes; fi
  if [ -z "$pol" ]; then
    printf 'name=%s\nfound=no\nspec_sha256=none\nattached=%s\nadopted=no\n' "$name" "$attached"
    return 0
  fi
  sha="$(jq -cS '.spec' <<<"$pol" | _policy_sha256)" || die "cannot hash the spec of InferencePolicy $name"
  if jq -e --arg p "$POLICY_POOL" '.metadata.generation as $g
      | any(.status.conditions[]?; .type == "Accepted" and .status == "True" and .observedGeneration == $g)
        and any(.status.referencedBy[]?; . == $p)' >/dev/null <<<"$pol"; then
    adopted=yes
  fi
  printf 'name=%s\nfound=yes\nspec_sha256=%s\nattached=%s\nadopted=%s\n' "$name" "$sha" "$attached" "$adopted"
}
