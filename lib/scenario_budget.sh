#!/usr/bin/env bash
# The latency-budget pieces of the cheaper-model demo: its two policies as
# shipped, per-candidate predictions for one decision, the budget invariant,
# the step's setup and verdict, and Kinference's observation event. Source
# this after lib/common.sh (and, for the readers, lib/scenario.sh); do not
# execute. Only scn_metrics_page and scn_observed_prediction touch the
# cluster; everything else is pure.
#
#   scn_metrics_page
#       one read of Kinference's admin /metrics (gw_open's forward)
#   scn_page_lines <metric> <page>
#       every sample of <metric> on a metrics page, "<series> <value>" per
#       line, sorted: scn_decision_delta's input, for a counter shown next
#       to a step and never scored
#   scn_candidate_predictions <before-page> <after-page> <name>=<pod-ip>...
#       each candidate's predicted time to first token for the one decision
#       between two metrics pages: "<name>=<ms>" per line, <ms> the change in
#       kinference_predicted_ttft_ms_sum for worker="<pod-ip>:<port>". Only
#       when the window is isolated: kinference_picks_total (every series)
#       rose by exactly 1, and each candidate's _count rose by exactly 1.
#       A worker is matched by its exact current pod IP (a series left by an
#       earlier pod is another worker), and must have exactly one _count and
#       one _sum series after the decision; a series absent before counts
#       from 0 (a labelled series has no sample until first observed).
#       Otherwise it prints one line, "not isolated: <reason>", and the step
#       reports only its destination and Kinference's emitted prediction.
#   scn_invariant_verdict <outcome> <budget-ms> <tie-ms> <worker>=<ms>...
#       the budget rule's invariant over every candidate it considered.
#       <outcome> is chosen=<worker> or refused. onEmpty is Reject, so:
#         selection: pass when the chosen worker is within the budget and
#           the lowest in-budget candidate by more than <tie-ms>; tie when
#           another in-budget candidate is within <tie-ms> of it; fail when
#           it is over budget, a lower in-budget candidate lost, or every
#           candidate was over budget (an unexpected success);
#         refusal: pass only when every candidate was over budget; fail
#           ("incorrect refusal") when any was within it.
#       Within the budget means at or below it (the rule drops greaterThan).
#       Prints "<pass|tie|fail|inconclusive>: <reason>".
#   scn_budget_setup <worker|none> <budget-ms> <worker>=<ms>...
#       met when exactly that one candidate (none: no candidate) is within
#       the budget, else unmet: whether the predictions put the candidates
#       where a single-survivor step needs them
#   scn_budget_verdict <precondition-state> <destination-verdict> <invariant-verdict> <setup>
#       the step's required check. A precondition that is not settled is
#       inconclusive whatever happened; then a failed invariant or
#       destination check fails; an invariant not checked, or an unmet setup
#       (met, unmet, unknown), is inconclusive; else the destination
#       verdict. tie counts as the invariant holding: it is reported as a tie.
#   scn_require_kinference_deployment <ctx>
#       die, naming it and NAMESPACE, unless Kinference's Deployment
#       (SCN_KINFERENCE_DEPLOYMENT) is there: the scenario reads its log
#   scn_observed_prediction <request-id> <since>
#       Kinference's own prediction for the chosen candidate, from the
#       request's observation event in its log ("first token observed", at
#       debug level, req = the request id), read since <since> (UTC):
#       "predicted_ms <ms>, workerset <ns>/<name>", or "none found" when the
#       log holds no such event. A log that cannot be read stops the run.
#       Shown, never scored.

# The cheaper-model policies as shipped (demos/cheaper-model/policies/),
# pinned as lib/scenario_run.sh pins the others: the name and the sha256 of
# the spec as sorted compact JSON. test/cheaper_model_lib.bats checks both
# hashes against the files.
# shellcheck disable=SC2034 # used by the cheaper-model scenarios
SCN_CHEAP_SIZE_NAME=cheaper-model-size
# shellcheck disable=SC2034
SCN_CHEAP_SIZE_SPEC_SHA256=296ea9c9f28cf324fd6108e3222bddd5f726c8354aa1e9380b57becda598a606
# shellcheck disable=SC2034
SCN_CHEAP_BUDGET_NAME=cheaper-model-budget
# shellcheck disable=SC2034
SCN_CHEAP_BUDGET_SPEC_SHA256=b9aad2a5dcf7e933bfda455e813b99201021feccac1e846340e0a9d3fe29dcf3
# The budget rule, the rule a request is refused by when every candidate is
# over budget; the budget it drops over (the policy's 404ms, in ms); and the
# tie tolerance, as Kinference reported it (tie_tolerance_ms 0.0) in every
# observation event of a recorded run on these pins.
# shellcheck disable=SC2034
SCN_CHEAP_BUDGET_RULE=within-budget
# shellcheck disable=SC2034
SCN_CHEAP_BUDGET_MS=404
# shellcheck disable=SC2034
SCN_CHEAP_TIE_MS=0
# The small model, the one small-a serves (demos/cheaper-model/additions/).
# shellcheck disable=SC2034
SCN_SMALL_MODEL=sim-model-small
# Kinference's Deployment, whose log holds the observation events.
SCN_KINFERENCE_DEPLOYMENT=kinference

scn_metrics_page() {
  [ "$#" -eq 0 ] || die "usage: scn_metrics_page"
  _scn_kinference_metrics
}

scn_page_lines() {
  [ "$#" -eq 2 ] && [ -n "$1" ] || die "usage: scn_page_lines <metric> <page>"
  awk -v n="$1" '!/^#/ { m = $1; base = m; sub(/\{.*/, "", base); if (base == n) print $1, $2 }' <<<"$2" | sort ||
    die "cannot read $1 from a metrics page"
}

scn_candidate_predictions() {
  local before="${1:-}" after="${2:-}" w specs=""
  [ "$#" -ge 3 ] || die "usage: scn_candidate_predictions <before-page> <after-page> <name>=<pod-ip>..."
  shift 2
  for w in "$@"; do
    [[ "$w" =~ ^[a-z0-9-]+=[0-9a-f.:]+$ ]] ||
      die "usage: scn_candidate_predictions <before-page> <after-page> <name>=<pod-ip>... ('$w' is not <name>=<pod-ip>)"
    specs+="$w"$'\n'
  done
  SCN_B="$before" SCN_A="$after" SCN_W="$specs" awk -v port="${SCN_COPY_PORT:-8000}" '
    function load(text, side,   n, lines, i, f, m, base, wk) {
      n = split(text, lines, "\n")
      for (i = 1; i <= n; i++) {
        if (lines[i] ~ /^#/ || split(lines[i], f, " ") < 2) continue
        m = f[1]; base = m; sub(/\{.*/, "", base)
        if (base == "kinference_picks_total") { picks[side] += f[2]; continue }
        if (base != "kinference_predicted_ttft_ms_count" && base != "kinference_predicted_ttft_ms_sum") continue
        wk = ""
        if (match(m, /worker="[^"]*"/)) wk = substr(m, RSTART + 8, RLENGTH - 9)
        seen[side, base, wk]++; val[side, base, wk] = f[2]
      }
    }
    function bad(why) { print "not isolated: " why; exit }
    BEGIN {
      load(ENVIRON["SCN_B"], "b"); load(ENVIRON["SCN_A"], "a")
      d = picks["a"] - picks["b"]
      if (d != 1) bad(sprintf("kinference_picks_total rose by %.10g, not 1", d))
      nw = split(ENVIRON["SCN_W"], ws, "\n"); out = ""
      for (i = 1; i <= nw; i++) {
        if (ws[i] == "") continue
        name = ws[i]; sub(/=.*/, "", name); wk = ws[i]; sub(/^[^=]*=/, "", wk); wk = wk ":" port
        who = sprintf("%s (worker=\"%s\")", name, wk)
        split("kinference_predicted_ttft_ms_count kinference_predicted_ttft_ms_sum", ms, " ")
        for (j = 1; j <= 2; j++) {
          if (seen["a", ms[j], wk] == 0) bad(who ": no " ms[j] " series after the decision")
          if (seen["a", ms[j], wk] > 1 || seen["b", ms[j], wk] > 1) bad(who ": more than one " ms[j] " series")
        }
        c = val["a", ms[1], wk] - val["b", ms[1], wk]
        if (c != 1) bad(sprintf("%s: kinference_predicted_ttft_ms_count rose by %.10g, not 1", who, c))
        s = val["a", ms[2], wk] - val["b", ms[2], wk]
        if (s < 0) bad(sprintf("%s: kinference_predicted_ttft_ms_sum fell by %.10g", who, -s))
        out = out sprintf("%s=%.10g\n", name, s)
      }
      printf "%s", out
    }' || die "scn_candidate_predictions: cannot read the metrics pages"
}

# _scn_num <value>: exit 0 when <value> is a plain non-negative number.
_scn_num() { [[ "$1" =~ ^[0-9]+([.][0-9]+)?$ ]]; }

scn_invariant_verdict() {
  local outcome="${1:-}" budget="${2:-}" tie="${3:-}" c chosen="" args=""
  [ "$#" -ge 4 ] || die "usage: scn_invariant_verdict <chosen=<worker>|refused> <budget-ms> <tie-ms> <worker>=<ms>..."
  if ! { _scn_num "$budget" && _scn_num "$tie"; }; then
    die "scn_invariant_verdict: budget '$budget' and tie '$tie' must be numbers of ms"
  fi
  shift 3
  case "$outcome" in
    refused) ;;
    chosen=?*) chosen="${outcome#chosen=}" ;;
    *) echo "inconclusive: the outcome must be chosen=<worker> or refused, not $outcome"; return 0 ;;
  esac
  for c in "$@"; do
    if ! [[ "$c" =~ ^[a-z0-9-]+=[0-9]+([.][0-9]+)?$ ]]; then echo "inconclusive: candidate $c is not <worker>=<ms>"; return 0; fi
    args+="$c"$'\n'
  done
  SCN_C="$args" awk -v chosen="$chosen" -v b="$budget" -v t="$tie" '
    BEGIN {
      n = split(ENVIRON["SCN_C"], cs, "\n"); within = 0; have = 0
      for (i = 1; i <= n; i++) {
        if (cs[i] == "") continue
        w = cs[i]; sub(/=.*/, "", w); m = cs[i]; sub(/^[^=]*=/, "", m); m += 0
        if (m <= b + 0) within++
        if (w == chosen) { have = 1; cm = m }
        else if (m <= b + 0 && (on == "" || m < om)) { on = w; om = m }
      }
      if (chosen == "") {
        if (within == 0) printf "pass: every candidate was over the %s ms budget\n", b
        else printf "fail: incorrect refusal, %d candidate(s) were within the %s ms budget\n", within, b
        exit
      }
      if (!have) { printf "inconclusive: the chosen worker %s is not among the candidates\n", chosen; exit }
      if (within == 0) { printf "fail: unexpected success, every candidate was over the %s ms budget\n", b; exit }
      if (cm > b + 0) { printf "fail: %s was over budget (%.10g ms > %s ms)\n", chosen, cm, b; exit }
      if (on == "") { printf "pass: %s is the only candidate within budget\n", chosen; exit }
      d = cm - om; if (d < 0) d = -d
      if (d <= t + 0) printf "tie: %s (%.10g ms) and %s (%.10g ms) are within %s ms\n", chosen, cm, on, om, t
      else if (cm < om) printf "pass: %s (%.10g ms) is the lowest within budget\n", chosen, cm
      else printf "fail: lower eligible candidate %s (%.10g ms) lost to %s (%.10g ms)\n", on, om, chosen, cm
    }' || die "scn_invariant_verdict: cannot compare the predictions"
}

scn_budget_setup() {
  local want="${1:-}" budget="${2:-}" c w ms inb=""
  if ! { [ "$#" -ge 3 ] && [ -n "$want" ] && _scn_num "$budget"; }; then
    die "usage: scn_budget_setup <worker|none> <budget-ms> <worker>=<ms>..."
  fi
  shift 2
  for c in "$@"; do
    [[ "$c" =~ ^[a-z0-9-]+=[0-9]+([.][0-9]+)?$ ]] || die "scn_budget_setup: candidate '$c' is not <worker>=<ms>"
    w="${c%%=*}"; ms="${c#*=}"
    if awk -v m="$ms" -v b="$budget" 'BEGIN { exit !(m + 0 <= b + 0) }'; then inb+="${inb:+ }$w"; fi
  done
  if { [ "$want" = none ] && [ -z "$inb" ]; } || [ "$inb" = "$want" ]; then echo met; else echo unmet; fi
}

scn_budget_verdict() {
  local pre="${1:-}" dest="${2:-}" inv="${3:-}" setup="${4:-}"
  [ "$#" -eq 4 ] || die "usage: scn_budget_verdict <precondition-state> <destination-verdict> <invariant-verdict> <setup>"
  case "$pre" in settled|changed) ;; *) die "scn_budget_verdict: precondition state '$pre' is not settled or changed" ;; esac
  case "$dest" in pass|fail|inconclusive) ;; *) die "scn_budget_verdict: destination verdict '$dest' is not pass, fail or inconclusive" ;; esac
  case "$inv" in pass|tie|fail|inconclusive) ;; *) die "scn_budget_verdict: invariant verdict '$inv' is not pass, tie, fail or inconclusive" ;; esac
  case "$setup" in met|unmet|unknown) ;; *) die "scn_budget_verdict: setup '$setup' is not met, unmet or unknown" ;; esac
  if [ "$pre" != settled ]; then echo inconclusive
  elif [ "$inv" = fail ] || [ "$dest" = fail ]; then echo fail
  elif [ "$inv" = inconclusive ] || [ "$setup" != met ]; then echo inconclusive
  else echo "$dest"; fi
}

scn_require_kinference_deployment() {
  local ctx="${1:-}" out
  [ "$#" -eq 1 ] && [ -n "$ctx" ] || die "usage: scn_require_kinference_deployment <kube-context>"
  out="$(kubectl --context "$ctx" get deployments.apps "$SCN_KINFERENCE_DEPLOYMENT" -n "$NAMESPACE" --ignore-not-found -o name)" ||
    die "cannot look up Kinference's Deployment $SCN_KINFERENCE_DEPLOYMENT in namespace $NAMESPACE (context $ctx)"
  [ -n "$out" ] ||
    die "Kinference's Deployment $SCN_KINFERENCE_DEPLOYMENT is not in namespace $NAMESPACE (context $ctx): the budget scenario reads its log for each decision's observation event; run: just demo cheaper-model install"
}

scn_observed_prediction() {
  local rid="${1:-}" since="${2:-}" logs found
  [ "$#" -eq 2 ] || die "usage: scn_observed_prediction <request-id> <since: YYYY-MM-DDTHH:MM:SSZ>"
  _scn_id_check scn_observed_prediction "$rid"
  _scn_since_check scn_observed_prediction "$since"
  logs="$(kubectl --context "$_SCN_CTX" logs -n "$NAMESPACE" "deploy/$SCN_KINFERENCE_DEPLOYMENT" --since-time="$since")" ||
    die "cannot read Kinference's log (deploy/$SCN_KINFERENCE_DEPLOYMENT in namespace $NAMESPACE, since $since, context $_SCN_CTX) for request $rid's observation event"
  found="$(jq -Rr --arg r "$rid" 'fromjson? | objects | select(.message == "first token observed" and .req == $r)
    | "predicted_ms \(.predicted_ms | if type == "number" then . + 0 else "missing" end), workerset \(.workerset // "unknown")"' <<<"$logs" | tail -n 1)" ||
    die "scn_observed_prediction: cannot read Kinference's log"
  printf '%s\n' "${found:-none found}"
}
