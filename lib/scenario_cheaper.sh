#!/usr/bin/env bash
# The cheaper-model demo's pieces: its size policy as shipped, the small
# model, and the metrics-page readers the size scenario shows the rule-match
# counter with. Source this after lib/common.sh (and, for scn_metrics_page,
# lib/scenario.sh); do not execute. Only scn_metrics_page touches the
# cluster.
#
#   scn_metrics_page
#       one read of Kinference's admin /metrics (gw_open's forward)
#   scn_page_lines <metric> <page>
#       every sample of <metric> on a metrics page, "<series> <value>" per
#       line, sorted: scn_decision_delta's input, for a counter shown next
#       to a step and never scored

# The cheaper-model size policy as shipped (demos/cheaper-model/policies/),
# pinned as lib/scenario_run.sh pins the others: the name and the sha256 of
# the spec as sorted compact JSON. test/cheaper_model_lib.bats checks the
# hash against the file.
# shellcheck disable=SC2034 # used by the cheaper-model scenario
SCN_CHEAP_SIZE_NAME=cheaper-model-size
# shellcheck disable=SC2034
SCN_CHEAP_SIZE_SPEC_SHA256=b0a2fa60ce1517d0c62f4a3409253bf3a196f6f69674e25b0c93d4932aab0e92
# The small model, the one small-a serves (demos/cheaper-model/additions/).
# shellcheck disable=SC2034
SCN_SMALL_MODEL=sim-model-small

scn_metrics_page() {
  [ "$#" -eq 0 ] || die "usage: scn_metrics_page"
  _scn_kinference_metrics
}

scn_page_lines() {
  [ "$#" -eq 2 ] && [ -n "$1" ] || die "usage: scn_page_lines <metric> <page>"
  awk -v n="$1" '!/^#/ { m = $1; base = m; sub(/\{.*/, "", base); if (base == n) print $1, $2 }' <<<"$2" | sort ||
    die "cannot read $1 from a metrics page"
}
