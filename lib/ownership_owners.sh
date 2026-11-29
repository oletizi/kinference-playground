#!/usr/bin/env bash
# Owner tags on ownership record entries. Sourced by lib/ownership.sh
# (source that file, not this one); do not execute.
#
#   own_record_owned <ctx> <owner> <entry>...
#       record each entry tagged with <owner> (a demo name), in one write.
#       An entry already recorded with this owner is left as it is; one
#       recorded with no owner (the base install's) or another owner is a
#       conflict: it dies naming it and writes nothing.
#   own_owned <ctx> <owner>
#       print the entries tagged <owner>, one per line, in record order
#   own_forget <ctx> <entry>...
#       drop each entry, and its uid and owner lines, in one write; an
#       entry not recorded is skipped
#
# The tags are the record's data.owners ("<entry> <owner>" lines), next to
# data.entries; see lib/ownership.sh.

# _own_owner_of <entry> <owners>: print the owner recorded for <entry>;
# nothing if none.
_own_owner_of() {
  local e o
  while read -r e o; do
    if [ -n "$e" ] && [ "$e" = "$1" ]; then printf '%s\n' "$o"; return 0; fi
  done <<<"$2"
}

# _own_valid_owner <owner>: true if <owner> can be a demo name.
_own_valid_owner() { [[ "$1" =~ ^[a-z0-9]([-a-z0-9]*[a-z0-9])?$ ]]; }

own_record_owned() {
  local ctx="${1:-}" owner="${2:-}" e have rec owners why="" bad=() taken=() added=0
  [ "$#" -ge 3 ] && [ -n "$ctx" ] || die "usage: own_record_owned <kube-context> <owner> <entry>..."
  shift 2
  [ -n "${NAMESPACE:-}" ] || die "own_record_owned: NAMESPACE is not set; call config_load first"
  _own_valid_owner "$owner" || die "own_record_owned: '$owner' is not a demo name"
  for e in "$@"; do _own_valid_entry "$e" || bad+=("$e"); done
  [ "${#bad[@]}" -eq 0 ] || die "own_record_owned: malformed entr(y/ies): ${bad[*]} (see the forms in lib/ownership.sh)"
  _own_load "$ctx"
  rec="$_OWN_REC"; owners="$_OWN_OWNERS"
  for e in "$@"; do
    _own_recorded "$e" "$rec" || continue
    have="$(_own_owner_of "$e" "$owners")"
    if [ -z "$have" ]; then taken+=("$e is recorded by the base install")
    elif [ "$have" != "$owner" ]; then taken+=("$e is recorded for $have"); fi
  done
  if [ "${#taken[@]}" -gt 0 ]; then
    for e in "${taken[@]}"; do why+="${why:+; }$e"; done
    die "own_record_owned: cannot record for $owner: $why"
  fi
  for e in "$@"; do
    _own_recorded "$e" "$rec" && continue
    if [ -n "$rec" ]; then rec+=$'\n'"$e"; else rec="$e"; fi
    if [ -n "$owners" ]; then owners+=$'\n'"$e $owner"; else owners="$e $owner"; fi
    added=1
  done
  [ "$added" = 1 ] || return 0
  _own_write "$ctx" "$rec" "$_OWN_UIDS" "$owners"
}

own_owned() {
  local ctx="${1:-}" owner="${2:-}" e
  [ "$#" -eq 2 ] && [ -n "$ctx" ] && [ -n "$owner" ] || die "usage: own_owned <kube-context> <owner>"
  [ -n "${NAMESPACE:-}" ] || die "own_owned: NAMESPACE is not set; call config_load first"
  _own_load "$ctx"
  while read -r e; do
    if [ -n "$e" ] && [ "$(_own_owner_of "$e" "$_OWN_OWNERS")" = "$owner" ]; then printf '%s\n' "$e"; fi
  done <<<"$_OWN_REC"
}

own_forget() {
  local ctx="${1:-}" e u rec="" uids="" owners="" drop changed=0 nl=$'\n'
  [ "$#" -ge 2 ] && [ -n "$ctx" ] || die "usage: own_forget <kube-context> <entry>..."
  shift
  [ -n "${NAMESPACE:-}" ] || die "own_forget: NAMESPACE is not set; call config_load first"
  drop="$(printf '%s\n' "$@")"
  _own_load "$ctx"
  while read -r e; do
    [ -n "$e" ] || continue
    if _own_recorded "$e" "$drop"; then changed=1; continue; fi
    rec+="${rec:+$nl}$e"
  done <<<"$_OWN_REC"
  [ "$changed" = 1 ] || return 0
  while read -r e u; do
    if [ -n "$e" ] && ! _own_recorded "$e" "$drop"; then uids+="${uids:+$nl}$e $u"; fi
  done <<<"$_OWN_UIDS"
  while read -r e u; do
    if [ -n "$e" ] && ! _own_recorded "$e" "$drop"; then owners+="${owners:+$nl}$e $u"; fi
  done <<<"$_OWN_OWNERS"
  _own_write "$ctx" "$rec" "$uids" "$owners"
}
