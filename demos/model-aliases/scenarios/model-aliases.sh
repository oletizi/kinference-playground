#!/usr/bin/env bash
# model-aliases: a stable name in front of a model. Two simulators, added to
# the shared cluster by this demo's additions: alias-x serves sim-alias-x
# under the aliases chat and chat-shared, and alias-y serves sim-alias-y
# under chat-shared. No policy is attached to the pool, so Kinference does
# basic model routing, aliases included. Run it with: just demo model-aliases run model-aliases
#
#   1. A request by the alias chat is served by alias-x, the one worker set
#      that declares it.
#   2. A request by the upstream name sim-alias-x is served by alias-x.
#   3. A request by the shared alias chat-shared is served by alias-x or
#      alias-y: either passes, and the step claims nothing about how
#      requests split (the README says why one went where it did).
#   4. A request for no-such-model, which no worker set serves, gets
#      Kinference's HTTP 503, "no workers serve model `no-such-model`".
#
# Every step is a required check. Before each request both alias simulators
# must be idle on a fresh, settled read (wait_idle), and right after it they
# are read again (idle_still) and their pods compared with the pods read
# before; any change around the request makes the step inconclusive. Where a
# request went comes only from its own response (lib/scenario.sh's
# attribution). What the response's model field names, for a request by an
# alias, is a capability finding: reported, never scored.
#
# Usage: model-aliases.sh <kube-context>

source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/prelude.sh"
trap scn_cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

PROBE="$SCN_PROMPTS/probe.txt"
TENANT=alias-app
ROUTING="no policy is attached, so Kinference does basic model routing: it considers every worker set that serves the model asked for, by its upstream name or an alias"

# upstream_of <destination>: the model the alias simulator serves, or "-".
upstream_of() {
  case "$1" in alias-x) echo sim-alias-x ;; alias-y) echo sim-alias-y ;; *) echo - ;; esac
}

# workerset_line <name>: the worker set's status.models, as Kinference wrote it.
workerset_line() {
  local json
  json="$(kubectl --context "$SCN_CTX" get "$ADD_IWS_RES" "$1" -n "$NAMESPACE" --ignore-not-found -o json)" ||
    die "cannot read worker set $1 in namespace $NAMESPACE (context $SCN_CTX)"
  [ -n "$json" ] || die "worker set $1 not found in namespace $NAMESPACE (context $SCN_CTX)"
  jq -r --arg n "$1" '"worker set \($n): Kinference reported: status.models " +
    ([.status.models[]? | "upstream \(.upstreamName // "none"), aliases " +
      ((.aliases // []) | if length == 0 then "none" else join(", ") end)]
     | if length == 0 then "none" else join("; ") end)' <<<"$json" ||
    die "cannot read the status of worker set $1"
}

# probe <n> <model>: the step's request, between fresh settled reads. Sets
# RESULT (send's JSON line) and PRE (the labelled precondition states).
probe() {
  local m0 m1 xb yb xa ya mem=changed
  m0="$(sims_membership alias-x alias-y)" || exit 1
  xb="$(wait_idle alias-x "$SCN_IDLE_TIMEOUT" sim-alias-x)" || exit 1
  yb="$(wait_idle alias-y "$SCN_IDLE_TIMEOUT" sim-alias-y)" || exit 1
  RESULT="$(send "step-$1" "$TENANT" "$PROBE" "$2")" || exit 1
  xa="$(idle_still alias-x sim-alias-x)" || exit 1
  ya="$(idle_still alias-y sim-alias-y)" || exit 1
  m1="$(sims_membership alias-x alias-y)" || exit 1
  if [ "$m0" = "$m1" ]; then mem=settled; fi
  PRE=("alias-x idle before=$xb" "alias-y idle before=$yb" "alias-x idle after=$xa" "alias-y idle after=$ya"
    "alias pods unchanged=$mem")
  scn_pre_line "${PRE[@]}"
}

# model_finding <n> <alias>: what step <n>'s response model field names.
model_finding() {
  local dest up models disp
  dest="$(jq -er '.destination' <<<"$RESULT")" || die "step $1: the send result has no destination"
  models="$(jq -c '.models' <<<"$RESULT")" || die "step $1: the send result has no models"
  up="$(upstream_of "$dest")"
  disp="$(classify_model_field "$2" "$up" "$models")" || exit 1
  echo "  response model field: $disp (a capability finding: reported, never scored)"
  scn_finding "model-aliases step $1: the response's model field, for a request by the alias $2" "$disp"
}

scn_header_no_policy model-aliases "$SCN_CTX" model-aliases
scn_require_additions .
gw_open "$SCN_CTX"
workerset_line alias-x
workerset_line alias-y

echo "-- step 1: a request by the alias chat"
probe 1 chat
v="$(scn_verdict served:alias-x "$RESULT" "${PRE[@]}")" || exit 1
why="$(scn_why "$ROUTING; only alias-x declares chat" "${PRE[@]}")" || exit 1
scn_step "$v" 1 alias-x "$RESULT" "$why" policy-reading
model_finding 1 chat
scn_required "model-aliases step 1: a request by the alias chat is served by alias-x, the worker set that declares it" "$v"

echo "-- step 2: a request by the upstream name sim-alias-x"
probe 2 sim-alias-x
v="$(scn_verdict served:alias-x "$RESULT" "${PRE[@]}")" || exit 1
why="$(scn_why "$ROUTING; only alias-x serves sim-alias-x, and its aliases do not hide that name" "${PRE[@]}")" || exit 1
scn_step "$v" 2 alias-x "$RESULT" "$why" policy-reading
scn_required "model-aliases step 2: a request by the upstream name sim-alias-x is served by alias-x" "$v"

echo "-- step 3: a request by the shared alias chat-shared"
probe 3 chat-shared
v="$(scn_verdict served:alias-x,alias-y "$RESULT" "${PRE[@]}")" || exit 1
why="$(scn_why "$ROUTING; alias-x and alias-y both declare chat-shared, so either may serve it" "${PRE[@]}")" || exit 1
scn_step "$v" 3 "alias-x or alias-y (both declare chat-shared)" "$RESULT" "$why" policy-reading
model_finding 3 chat-shared
d3="$(jq -r '.destination' <<<"$RESULT")" || die "step 3: the send result has no destination"
case "$d3" in
  alias-x|alias-y) scn_observation "model-aliases step 3: which declaring worker set served chat-shared" \
    "$d3; either passes, and one request says nothing about how requests split" ;;
  *) scn_observation "model-aliases step 3: which declaring worker set served chat-shared" "neither (destination $d3)" ;;
esac
scn_required "model-aliases step 3: a request by the shared alias chat-shared is served by a worker set that declares it (alias-x or alias-y)" "$v"

echo "-- step 4: a request for a model no worker set serves"
probe 4 no-such-model
v="$(scn_verdict no-workers:no-such-model "$RESULT" "${PRE[@]}")" || exit 1
why="$(scn_why "no worker set declares no-such-model as its model or an alias, so there is nothing to route it to" "${PRE[@]}")" || exit 1
# Kinference's own words only when the 503 carried its no-workers text.
src="$(jq -r 'if .status == 503 and (.text // "") != "" then "kinference" else "policy-reading" end' <<<"$RESULT")" ||
  die "step 4: cannot read the send result"
scn_step "$v" 4 "HTTP 503 with Kinference's no-workers text" "$RESULT" "$why" "$src"
scn_required "model-aliases step 4: a request for no-such-model, which no worker set serves, gets Kinference's 503" "$v"

rc=0
scn_summary || rc=$?
exit "$rc"
