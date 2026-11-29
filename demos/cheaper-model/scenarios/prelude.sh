#!/usr/bin/env bash
# Sourced by each scenario script (just demo cheaper-model run <scenario>); do not execute.
# Loads the libraries, enters the demo directory, loads config.local.env and
# pins.env, and checks the kube-context argument. The demo directory is this
# directory's parent; config.local.env is at the playground root and pins.env
# in base/ (lib/paths.sh). INSTALL_DEMO_DIR, when set, overrides all three:
# the scenario runs in it and reads both files from it. The scenario script itself
# sets its traps (trap scn_cleanup EXIT, plus INT and TERM): see
# lib/scenario.sh.

_SCN_SCRIPTS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
_SCN_REPO="$(cd "$_SCN_SCRIPTS/../../.." && pwd)"
# shellcheck source=lib/common.sh
source "$_SCN_REPO/lib/common.sh"
# shellcheck source=lib/paths.sh
source "$_SCN_REPO/lib/paths.sh"
# shellcheck source=lib/config.sh
source "$_SCN_REPO/lib/config.sh"
# shellcheck source=lib/policy.sh
source "$_SCN_REPO/lib/policy.sh"
# shellcheck source=lib/scenario.sh
source "$_SCN_REPO/lib/scenario.sh"
# shellcheck source=lib/findings.sh
source "$_SCN_REPO/lib/findings.sh"
# shellcheck source=lib/scenario_run.sh
source "$_SCN_REPO/lib/scenario_run.sh"
# shellcheck source=lib/scenario_cheaper.sh
source "$_SCN_REPO/lib/scenario_cheaper.sh"

# Synthetic prompts written for the playground (see prompts/README.md).
# shellcheck disable=SC2034 # used by the scenario scripts
SCN_PROMPTS="$_SCN_SCRIPTS/prompts"

if [ -n "${INSTALL_DEMO_DIR:-}" ]; then
  _SCN_DEMO="$INSTALL_DEMO_DIR"; _SCN_CONFIG_DIR="$INSTALL_DEMO_DIR"; _SCN_PINS_DIR="$INSTALL_DEMO_DIR"
else
  _SCN_DEMO="$(cd "$_SCN_SCRIPTS/.." && pwd)"; _SCN_CONFIG_DIR="$(pg_root)"; _SCN_PINS_DIR="$(pg_base_dir)"
  pg_refuse_old_layout "$_SCN_DEMO"
fi
cd "$_SCN_DEMO" || die "cannot enter the demo directory $_SCN_DEMO"
config_load "$_SCN_CONFIG_DIR"
[ -f "$_SCN_PINS_DIR/pins.env" ] || die "pins.env not found in $_SCN_PINS_DIR"
# shellcheck source=base/pins.env
source "$_SCN_PINS_DIR/pins.env"

SCN_CTX="${1:-}"
[ -n "$SCN_CTX" ] || die "usage: $(basename "$0") <kube-context> (run it with: just demo $(basename "$(dirname "$_SCN_SCRIPTS")") run <scenario>)"
