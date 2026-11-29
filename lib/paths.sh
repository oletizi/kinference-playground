#!/usr/bin/env bash
# The playground's layout. Source this (after lib/common.sh); do not execute.
#
#   pg_root                       print the repository root
#   pg_base_dir                   print <root>/base: the setup every demo shares
#                                 (cluster/, manifests/, values/, pins.env,
#                                 config.example.env)
#   pg_state_dir                  print <root>/.state: the runtime state every
#                                 demo shares (kubeconfig, kinfctl, records)
#   pg_refuse_old_layout <demo>   die if <demo> still holds config.local.env or
#                                 .state/ from the per-demo layout
#
# The reader's config.local.env sits at the root, next to .state/, so a
# reader who ran one demo runs another against the same cluster.

_PG_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

pg_root() { printf '%s\n' "$_PG_ROOT"; }

pg_base_dir() { printf '%s/base\n' "$_PG_ROOT"; }

pg_state_dir() { printf '%s/.state\n' "$_PG_ROOT"; }

pg_refuse_old_layout() {
  local dir="${1:-}" abs f
  [ -n "$dir" ] || die "pg_refuse_old_layout: demo directory argument is required"
  abs="$(cd "$dir" && pwd)" || die "pg_refuse_old_layout: cannot enter $dir"
  for f in config.local.env .state; do
    if [ -e "$abs/$f" ]; then
      die "found $abs/$f from an earlier playground layout; move config.local.env and .state/ to the playground root ($_PG_ROOT) and rerun"
    fi
  done
}
