#!/usr/bin/env bash
# Shared helpers for all demos. Source this; do not execute.
set -euo pipefail

log() { printf '[%s] %s\n' "$(basename "${0}")" "$*" >&2; }

die() {
  printf '[error] %s\n' "$*" >&2
  exit 1
}

# need <tool>...: die naming every tool that is not on PATH.
need() {
  local missing=() t
  for t in "$@"; do
    command -v "$t" >/dev/null 2>&1 || missing+=("$t")
  done
  if [ "${#missing[@]}" -gt 0 ]; then
    die "missing required tool(s): ${missing[*]}"
  fi
}
