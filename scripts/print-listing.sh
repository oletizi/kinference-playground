#!/usr/bin/env bash
# Print a policy manifest's spec.rules block as the article shows it: from
# the "rules:" line to the end of the block, dedented by two spaces, blank
# lines dropped. The article's listing is always printed from a manifest that
# kinfctl checked (just demo routing-policy policy-check), never checked on
# its own. Usage: scripts/print-listing.sh <manifest>
set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "usage: print-listing.sh <manifest>" >&2
  exit 2
fi
manifest="$1"
[ -f "$manifest" ] || { echo "print-listing: manifest not found: $manifest" >&2; exit 1; }

awk '
  !found && /^  rules:[[:space:]]*$/ { found = 1; inblock = 1; print substr($0, 3); next }
  inblock {
    if ($0 ~ /^[[:space:]]*$/) { next }
    if ($0 ~ /^   /) { print substr($0, 3); next }
    inblock = 0
  }
  END {
    if (!found) {
      print "print-listing: no spec.rules block (a two-space-indented rules: line) in " FILENAME > "/dev/stderr"
      exit 1
    }
  }
' "$manifest"
