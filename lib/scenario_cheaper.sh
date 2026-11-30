#!/usr/bin/env bash
# The cheaper-model demo's pieces: its policy as shipped, the small model,
# and the metrics-page readers the simple-prompts scenario shows the
# rule-match counter and each candidate's predicted time to first token
# with. Source this after lib/common.sh (and, for scn_metrics_page,
# lib/scenario.sh); do not execute. Only scn_metrics_page touches the
# cluster.
#
#   scn_metrics_page
#       one read of Kinference's admin /metrics (gw_open's forward)
#   scn_page_lines <metric> <page>
#       every sample of <metric> on a metrics page, "<series> <value>" per
#       line, sorted: scn_decision_delta's input, for a counter shown next
#       to a step and never scored
#   scn_predictions_line <page-before> <page-after> <simulator>=<pod-ip>...
#       each simulator's kinference_predicted_ttft_ms for the one pick
#       between two metrics pages, as "<simulator> <ms> ms" (whole ms) or
#       "<simulator> none" when its series did not move (it was not a
#       candidate), joined by ", ". The window must hold exactly one pick:
#       kinference_picks_total rose by 1 and each moved series by 1.
#       Otherwise prints "not shown: <reasons>". A series absent from the
#       first page counts from 0. Shown next to a step, never scored.

# The cheaper-model policy as shipped (demos/cheaper-model/policies/), pinned
# as lib/scenario_run.sh pins the others: the name and the sha256 of the
# spec as sorted compact JSON. test/cheaper_model_lib.bats checks the hash
# against the file.
# shellcheck disable=SC2034 # used by the cheaper-model scenario
SCN_CHEAP_NAME=cheaper-model
# shellcheck disable=SC2034
SCN_CHEAP_SPEC_SHA256=d50b61d4444771742f7583ae74ff7ed667c87eb79e7f8a604e62ca66254debc8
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

scn_predictions_line() {
  local a usage="usage: scn_predictions_line <page-before> <page-after> <simulator>=<pod-ip>..."
  [ "$#" -ge 3 ] || die "$usage"
  for a in "${@:3}"; do [[ "$a" =~ ^[a-z0-9-]+=[0-9a-f.:]+$ ]] || die "$usage (not <simulator>=<pod-ip>: '$a')"; done
  SCN_BEFORE="$1" SCN_AFTER="$2" awk -v sims="${*:3}" '
    function load(text, into,   n, i, l, f, base) {
      n = split(text, l, "\n")
      for (i = 1; i <= n; i++) {
        if (l[i] ~ /^#/ || split(l[i], f, " ") != 2) continue
        base = f[1]; sub(/\{.*/, "", base)
        if (base == "kinference_picks_total") into["picks"] += f[2]
        else if (base == "kinference_predicted_ttft_ms_count" || base == "kinference_predicted_ttft_ms_sum") into[f[1]] = f[2]
      }
    }
    BEGIN {
      load(ENVIRON["SCN_BEFORE"], pre); load(ENVIRON["SCN_AFTER"], post)
      why = ""; out = ""; moved_any = 0
      pd = post["picks"] - pre["picks"]
      if (pd != 1) why = "kinference_picks_total rose by " pd ", not 1"
      ns = split(sims, s, " ")
      for (i = 1; i <= ns; i++) {
        split(s[i], kv, "="); name = kv[1]; w = "worker=\"" kv[2] ":8000\""
        best = ""; bad = ""
        for (k in post) {
          if (k !~ /^kinference_predicted_ttft_ms_count\{/ || index(k, w) == 0) continue
          d = post[k] - ((k in pre) ? pre[k] : 0)
          if (d == 0) continue
          if (d != 1) { bad = d; continue }
          sk = k; sub(/_count\{/, "_sum{", sk)
          v = post[sk] - ((sk in pre) ? pre[sk] : 0)
          if (best == "" || v < best) best = v
        }
        if (bad != "") { why = why (why == "" ? "" : "; ") name ": a series moved by " bad; moved_any = 1 }
        else if (best == "") out = out (out == "" ? "" : ", ") name " none"
        else { out = out (out == "" ? "" : ", ") name " " sprintf("%.0f", best) " ms"; moved_any = 1 }
      }
      if (!moved_any) why = why (why == "" ? "" : "; ") "no candidate'"'"'s series moved"
      print (why == "" ? out : "not shown: " why)
    }' || die "scn_predictions_line: cannot compare the predictions"
}
