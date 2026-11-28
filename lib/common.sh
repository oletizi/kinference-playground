#!/usr/bin/env bash
# Shared helpers for all demos. Source this; do not execute.
set -euo pipefail

log() { printf '[%s] %s\n' "$(basename "${0}")" "$*" >&2; }

die() {
  printf '[error] %s\n' "$*" >&2
  exit 1
}

# helm_major: print 3 or 4 for the helm on PATH; die naming any other version.
# Every run on a cluster used Helm 4; the Helm 3 differences (list -a) are
# covered by stub tests only.
helm_major() {
  local v
  v="$(helm version --template '{{.Version}}')" || die "cannot run helm version"
  case "$v" in
    v3.*) echo 3 ;;
    v4.*) echo 4 ;;
    *) die "helm version '$v' is not supported; use Helm 4, which the playground was run with; Helm 3 is accepted, but only the playground's stub tests have exercised it" ;;
  esac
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
