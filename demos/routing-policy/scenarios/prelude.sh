#!/usr/bin/env bash
# Sourced by each scenario script (just run <scenario>); do not execute.
# Loads the libraries, enters the demo directory, loads config.local.env and
# pins.env, and checks the kube-context argument. The demo directory is
# INSTALL_DEMO_DIR, else this directory's parent. The scenario script itself
# sets its traps (trap scn_cleanup EXIT, plus INT and TERM): see
# lib/scenario.sh.

_SCN_SCRIPTS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
_SCN_REPO="$(cd "$_SCN_SCRIPTS/../../.." && pwd)"
# shellcheck source=lib/common.sh
source "$_SCN_REPO/lib/common.sh"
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

# Synthetic prompts written for the playground (see prompts/README.md).
# shellcheck disable=SC2034 # used by the scenario scripts
SCN_PROMPTS="$_SCN_SCRIPTS/prompts"

INSTALL_DEMO_DIR="${INSTALL_DEMO_DIR:-$(cd "$_SCN_SCRIPTS/.." && pwd)}"
cd "$INSTALL_DEMO_DIR" || die "cannot enter the demo directory $INSTALL_DEMO_DIR"
config_load .
[ -f pins.env ] || die "pins.env not found in $INSTALL_DEMO_DIR"
# shellcheck source=demos/routing-policy/pins.env
source ./pins.env

SCN_CTX="${1:-}"
[ -n "$SCN_CTX" ] || die "usage: $(basename "$0") <kube-context> (run it with: just run <scenario>)"
