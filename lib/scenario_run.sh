#!/usr/bin/env bash
# What every scenario script shares: the scenario names, the example
# policy precondition and report header, one way to turn preconditions and a result
# into a step's verdict, and the summary. Source this (after lib/common.sh,
# lib/policy.sh, lib/scenario.sh and lib/findings.sh, with config_load done
# and the demo's pins.env sourced); do not execute.
#
#   scn_check_name <demo-dir> <name>
#                                die unless <name> is one of the demo's
#                                scenarios (its scenarios/*.sh but prelude.sh),
#                                listing them
#   scn_require_additions <demo-dir>
#                                die, naming what is missing and
#                                "just demo <name> additions-install", unless
#                                the demo's additions are installed
#                                (additions_present, lib/additions.sh; needs
#                                SCN_CTX from the demo's prelude). Every
#                                scenario that needs additions starts with it
#   scn_header <scenario> <ctx>  print the report header and stop unless
#                                the example policy is in effect
#                                (scn_require_example_policy)
#   scn_header_policy <scenario> <ctx> <label> <name> <spec-sha256> <demo> <file>
#                                the same for a demo whose scenarios describe
#                                another pinned policy (scn_require_policy)
#   scn_header_no_policy <scenario> <ctx> <demo>
#                                the same for a demo whose scenarios need no
#                                policy attached (scn_require_no_policy)
#   scn_require_no_policy <ctx> <demo>
#                                print that no policy is in effect; die,
#                                changing nothing, if the pool's
#                                spec.policyRef names anything, naming it and
#                                "just demo <demo> policy-detach". It never
#                                detaches another demo's policy itself.
#   scn_require_example_policy <ctx>
#                                print the policy in effect; die unless it is
#                                the shipped example policy (the pinned name and
#                                spec hash below, not whatever the file now
#                                holds), attached to the pool and adopted by
#                                Kinference
#   scn_require_policy <ctx> <label> <name> <spec-sha256> <demo> <file>
#                                the same check for any pinned policy: <label>
#                                names it in messages ("example policy"),
#                                <file> is its path in demos/<demo>/
#   scn_preconds <state>...      settled when every state is settled (a queue
#                                or idle wait) or verified (a warm or reset);
#                                anything else: changed. The one place a
#                                step's preconditions are combined.
#                                A state may carry a label: "<label>=<state>"
#                                (e.g. "copy-a idle=settled").
#   scn_pre_line <label=state>...
#                                print a step's preconditions on one line
#   scn_why <explanation> <label=state>...
#                                the explanation when the preconditions all
#                                held; otherwise a line saying they did not,
#                                so no explanation is offered for a step that
#                                did not test what it meant to
#   scn_source <actual-json>     report_line's source: kinference for a 403
#                                naming a rule, else policy-reading
#   scn_verdict <expect> <actual-json> <state>...
#                                check_result with scn_preconds of the states:
#                                pass | fail | inconclusive
#   scn_provider_verdict <verdict> <absent|present|uncovered>
#                                a step that also claims the provider stand-in
#                                received nothing: present fails it whatever
#                                else happened; uncovered makes a pass
#                                inconclusive (the log cannot show absence)
#   scn_rejection_verdict <policy_check-status> <output>
#                                broken-policy's check of one mistake: pass
#                                only on status 1 with kinfctl's own E or W
#                                finding lines; 0 is fail (a broken policy
#                                accepted); anything else inconclusive
#   scn_served_copy <actual-json>
#                                copy-a or copy-b when the evidence says that
#                                copy served the request, else unknown
#   scn_other_copy <copy>        the other simulator copy
#   scn_combine <verdict>...     one verdict for a step of several requests:
#                                fail if any failed, else inconclusive if any
#                                was, else pass
#   scn_step5_observation <precondition-state> <step-5-copy> <step-3-copy>
#                                cache-vs-load step 5's disposition: what
#                                Kinference picked, next to where the no-cache
#                                control went; never scored
#   scn_step <verdict> <step> <expect> <actual-json> <explanation> <source>
#                                one report line (report_line) with its
#                                verdict in front of it. On fail or
#                                inconclusive the explanation is labelled
#                                "the policy intended:", not "per the
#                                policy:": it is not what happened
#   scn_required <name> <pass|fail|inconclusive>
#   scn_finding <name> <disposition>
#   scn_observation <name> <what was observed>
#                                record a required check, a capability
#                                finding or an unscored observation for the
#                                summary (in the scenario's
#                                own shell, not in $(...))
#   scn_decision_delta <before> <after>
#                                from two decision_outcomes reads, each
#                                series that moved and by how much ("<labels>
#                                +<n>", joined by "; "), a series new in
#                                <after> counted from 0; "no outcome moved"
#                                if none did. Shown next to a step, never
#                                scored, never a per-request receipt
#   scn_summary                  print every required check and finding;
#                                return 0 only when every required check
#                                passed. Findings never change the result.

_SCN_RUN_LIB="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/additions.sh
source "$_SCN_RUN_LIB/additions.sh"

# The example policy as shipped: its name and the sha256 of its spec, hashed as
# policy_in_effect hashes the live object (the spec as sorted compact JSON).
# The scenarios' explanations describe this policy's rules (the queue limit
# of 2, the research tenant, onEmpty: Reject), so they run only while it is
# in effect, never against an edited copy, even one saved over
# policies/example-policy.yaml. test/scenarios.bats checks this hash against
# that file.
SCN_EXAMPLE_NAME=sensitive-local
SCN_EXAMPLE_SPEC_SHA256=12afb7204702e729ce27b1aadefc8878e0f0dac553ca3adfb19f3040a0d789a4
# The rule a research request is refused by when every copy is excluded.
# shellcheck disable=SC2034 # used by the scenario scripts
SCN_RESEARCH_RULE=sensitive-workloads-stay-local

# The provider-burst policy as shipped (demos/provider-burst/policies/
# provider-burst.yaml), pinned the same way; test/provider_burst.bats checks
# this hash against that file. Its one rule, which a burst-restricted request
# is refused by when every copy is busy.
# shellcheck disable=SC2034 # used by the provider-burst scenario
SCN_BURST_NAME=provider-burst
# shellcheck disable=SC2034
SCN_BURST_SPEC_SHA256=ff0349edf44fe826e3622b47d3f846f4132e9e7257599bae1eec4595fa26ca5f
# shellcheck disable=SC2034
SCN_BURST_RULE=burst-to-provider

# The batch-headroom policy as shipped (demos/batch-headroom/policies/
# batch-headroom.yaml), pinned the same way (test/batch_headroom.bats), and
# the rule a batch-jobs request is refused by when no copy has room.
# shellcheck disable=SC2034 # used by the batch-headroom scenario
SCN_BATCH_NAME=batch-headroom
# shellcheck disable=SC2034
SCN_BATCH_SPEC_SHA256=62886f898d46181e36ac09e217399ddf7bdd30b428bbe1d127dfb3082386cdcb
# shellcheck disable=SC2034
SCN_BATCH_RULE=batch-needs-headroom

_SCN_REQ_NAMES=()
_SCN_REQ_VERDICTS=()
_SCN_FIND_NAMES=()
_SCN_FIND_DISPS=()
_SCN_OBS_NAMES=()
_SCN_OBS_DISPS=()

scn_check_name() {
  local dir="${1:-}" want="${2:-}" f n names=""
  [ "$#" -eq 2 ] && [ -n "$dir" ] || die "usage: scn_check_name <demo-dir> <name>"
  [ -d "$dir/scenarios" ] || die "no scenarios directory in $dir"
  for f in "$dir"/scenarios/*.sh; do
    [ -f "$f" ] || continue
    n="$(basename "$f" .sh)"
    [ "$n" != prelude ] || continue
    if [ -n "$want" ] && [ "$want" = "$n" ]; then return 0; fi
    names+="${names:+ }$n"
  done
  [ -n "$names" ] || die "$dir/scenarios holds no scenario scripts"
  die "unknown scenario '$want'; the scenarios are: $names (just demo $(basename "$(cd "$dir" && pwd)") run <scenario>)"
}

scn_require_additions() {
  local dir="${1:-}" demo out
  [ "$#" -eq 1 ] && [ -n "$dir" ] || die "usage: scn_require_additions <demo-dir>"
  [ -n "${SCN_CTX:-}" ] || die "scn_require_additions: SCN_CTX is not set; source the demo's scenarios/prelude.sh first"
  demo="$(_add_demo "$dir")" || exit 1
  if out="$(additions_present "$SCN_CTX" "$dir" 2>&1)"; then return 0; fi
  die "this scenario needs $demo's additions, which are not all installed: $(printf '%s' "$out" | tr '\n' ';' | sed 's/;/; /g'). Install them with: just demo $demo additions-install"
}

# _scn_field <key> <key=value lines>: the value of <key>, or "unknown".
_scn_field() {
  local v
  v="$(awk -F= -v k="$1" '$1 == k { sub(/^[^=]*=/, ""); print; exit }' <<<"$2")"
  printf '%s\n' "${v:-unknown}"
}

scn_require_policy() {
  local ctx="${1:-}" label="${2:-}" wname="${3:-}" wsha="${4:-}" demo="${5:-}" file="${6:-}" pie name sha att adp
  [ "$#" -eq 6 ] && [ -n "$ctx" ] && [ -n "$label" ] && [ -n "$wname" ] && [ -n "$wsha" ] && [ -n "$demo" ] && [ -n "$file" ] ||
    die "usage: scn_require_policy <kube-context> <label> <name> <spec-sha256> <demo> <policy-file>"
  pie="$(policy_in_effect "$ctx")" || exit 1
  name="$(_scn_field name "$pie")"; sha="$(_scn_field spec_sha256 "$pie")"
  att="$(_scn_field attached "$pie")"; adp="$(_scn_field adopted "$pie")"
  printf 'policy in effect: %s (spec sha256 %s), attached=%s adopted=%s\n' "$name" "$sha" "$att" "$adp"
  if [ "$name" = "$wname" ] && [ "$sha" = "$wsha" ] && [ "$att" = yes ] && [ "$adp" = yes ]; then
    printf 'The %s (%s, spec sha256 %s) is in effect: attached to pool %s and adopted by Kinference\n' "$label" "$wname" "$wsha" "$POLICY_POOL"
    return 0
  fi
  die "the scenarios run only while the $label as shipped (policy $wname, spec sha256 $wsha) is attached to pool $POLICY_POOL and adopted by Kinference: their explanations describe its rules, so they do not run against an edited or different policy. In effect now: $name (spec sha256 $sha, attached=$att, adopted=$adp). To restore the $label, from the top of the playground run: git checkout -- demos/$demo/$file, then: just demo $demo policy-apply $file"
}

scn_require_no_policy() {
  local ctx="${1:-}" demo="${2:-}" pool raw
  [ "$#" -eq 2 ] && [ -n "$ctx" ] && [ -n "$demo" ] || die "usage: scn_require_no_policy <kube-context> <demo>"
  _policy_need_ns scn_require_no_policy
  pool="$(_policy_read_pool "$ctx")" || exit 1
  raw="$(_policy_ref_raw "$pool")" || die "cannot read spec.policyRef of pool $POLICY_POOL"
  if [ -z "$raw" ]; then
    printf 'policy in effect: none (pool %s has no spec.policyRef)\n' "$POLICY_POOL"
    return 0
  fi
  die "the $demo scenarios run only while no policy is attached to pool $POLICY_POOL: with no policyRef Kinference does basic model routing, aliases included, and that is what they show. In effect now: $raw. The scenario changed nothing, and it never detaches another demo's policy itself. Detach it (the policy stays in the cluster; its demo's policy-apply attaches it again) with: just demo $demo policy-detach"
}

scn_header_no_policy() {
  [ "$#" -eq 3 ] && [ -n "$1" ] && [ -n "$2" ] && [ -n "$3" ] ||
    die "usage: scn_header_no_policy <scenario> <kube-context> <demo>"
  _scn_header_lines "$1" "$2"
  scn_require_no_policy "$2" "$3"
}

scn_require_example_policy() {
  [ -n "${1:-}" ] || die "usage: scn_require_example_policy <kube-context>"
  scn_require_policy "$1" "example policy" "$SCN_EXAMPLE_NAME" "$SCN_EXAMPLE_SPEC_SHA256" routing-policy policies/example-policy.yaml
}

# _scn_header_lines <scenario> <ctx>: the report's first two lines.
_scn_header_lines() {
  [ -n "${KINFERENCE_VERSION:-}" ] || die "KINFERENCE_VERSION is not set; source the demo's pins.env first"
  printf '== scenario %s (context %s, namespace %s)\n' "$1" "$2" "$NAMESPACE"
  printf 'Kinference %s. The model servers are simulators: every timing here is simulated, not a measurement of real inference.\n' "$KINFERENCE_VERSION"
}

scn_header() {
  local name="${1:-}" ctx="${2:-}"
  [ -n "$name" ] && [ -n "$ctx" ] || die "usage: scn_header <scenario> <kube-context>"
  _scn_header_lines "$name" "$ctx"
  scn_require_example_policy "$ctx"
}

scn_header_policy() {
  [ "$#" -eq 7 ] && [ -n "$1" ] && [ -n "$2" ] ||
    die "usage: scn_header_policy <scenario> <kube-context> <label> <name> <spec-sha256> <demo> <policy-file>"
  _scn_header_lines "$1" "$2"
  scn_require_policy "$2" "$3" "$4" "$5" "$6" "$7"
}

scn_preconds() {
  local a s
  [ "$#" -gt 0 ] || die "scn_preconds: no precondition states given"
  for a in "$@"; do
    s="${a##*=}"
    case "$s" in
      settled|verified) ;;
      changed|timeout|unverified) echo changed; return 0 ;;
      *) die "scn_preconds: '$s' is not a precondition state (settled, verified, changed, timeout, unverified)" ;;
    esac
  done
  echo settled
}

scn_pre_line() {
  local a out=""
  [ "$#" -gt 0 ] || die "usage: scn_pre_line <label=state>..."
  for a in "$@"; do out+="${out:+, }$a"; done
  printf '  preconditions: %s\n' "$out"
}

scn_why() {
  local text="${1:-}" state
  [ "$#" -ge 2 ] || die "usage: scn_why <explanation> <label=state>..."
  shift
  state="$(scn_preconds "$@")" || exit 1
  if [ "$state" = settled ]; then
    printf '%s\n' "$text"
  else
    printf 'the preconditions did not hold (see the preconditions line), so this step did not test what it meant to\n'
  fi
}

scn_source() {
  local s r
  s="$(jq -er '.status' <<<"${1:-}" 2>/dev/null)" || die "scn_source: '${1:-}' is not a send result"
  r="$(jq -r '.rule // ""' <<<"$1")" || die "scn_source: cannot read the rule of '$1'"
  if [ "$s" = 403 ] && [ -n "$r" ]; then echo kinference; else echo policy-reading; fi
}

scn_verdict() {
  local expect="${1:-}" actual="${2:-}" state
  [ "$#" -ge 3 ] || die "usage: scn_verdict <expect> <actual-json> <state>..."
  shift 2
  state="$(scn_preconds "$@")" || exit 1
  check_result "$expect" "$actual" "$state"
}

scn_provider_verdict() {
  case "${2:-}" in absent|present|uncovered) ;; *) die "scn_provider_verdict: provider state '${2:-}' is not absent, present or uncovered" ;; esac
  case "${1:-}" in pass|fail|inconclusive) ;; *) die "scn_provider_verdict: verdict '${1:-}' is not pass, fail or inconclusive" ;; esac
  if [ "$2" = present ]; then echo fail
  elif [ "$1" = pass ] && [ "$2" = uncovered ]; then echo inconclusive
  else echo "$1"; fi
}

scn_rejection_verdict() {
  local rc="${1:-}" out="${2:-}"
  [ "$#" -eq 2 ] || die "usage: scn_rejection_verdict <policy_check-status> <output>"
  case "$rc" in
    0) echo fail ;;
    1) if grep -Eq '^[EW] ' <<<"$out"; then echo pass; else echo inconclusive; fi ;;
    *) echo inconclusive ;;
  esac
}

scn_served_copy() {
  local d s
  d="$(jq -er '.destination // "unknown"' <<<"${1:-}" 2>/dev/null)" || die "scn_served_copy: '${1:-}' is not a send result"
  s="$(jq -r '.status' <<<"$1")" || die "scn_served_copy: cannot read the status of '$1'"
  case "$s:$d" in 200:copy-a|200:copy-b) echo "$d" ;; *) echo unknown ;; esac
}

scn_other_copy() {
  case "${1:-}" in copy-a) echo copy-b ;; copy-b) echo copy-a ;; *) die "scn_other_copy: '${1:-}' is not a simulator copy" ;; esac
}

scn_step() {
  local verdict="${1:-}" line
  [ "$#" -eq 6 ] || die "usage: scn_step <verdict> <step> <expect> <actual-json> <explanation> <source>"
  shift
  line="$(report_line "$@")" || exit 1
  case "$verdict" in
    fail|inconclusive) line="${line/per the policy: /the policy intended: }" ;;
  esac
  printf '[%s] %s\n' "$verdict" "$line"
}

scn_combine() {
  local v out=pass
  [ "$#" -gt 0 ] || die "usage: scn_combine <verdict>..."
  for v in "$@"; do
    case "$v" in
      fail) out=fail ;;
      inconclusive) if [ "$out" = pass ]; then out=inconclusive; fi ;;
      pass) ;;
      *) die "scn_combine: '$v' is not pass, fail or inconclusive" ;;
    esac
  done
  echo "$out"
}

scn_step5_observation() {
  local pre="${1:-}" d5="${2:-}" d3="${3:-}" control
  [ "$#" -eq 3 ] || die "usage: scn_step5_observation <precondition-state> <step-5-copy> <step-3-copy>"
  control="the no-cache control (step 3) went to $d3"
  if [ "$d5" = unknown ]; then
    echo "inconclusive: no evidence of the serving copy ($control); reported, not scored"
  elif [ "$pre" != settled ]; then
    echo "inconclusive: the preconditions did not hold (destination $d5; $control); reported, not scored"
  else
    echo "observed: Kinference picked $d5; $control; reported, not scored"
  fi
}

scn_decision_delta() {
  [ "$#" -eq 2 ] || die "usage: scn_decision_delta <before> <after>"
  SCN_BEFORE="$1" SCN_AFTER="$2" awk 'BEGIN {
      nb = split(ENVIRON["SCN_BEFORE"], b, "\n"); for (i = 1; i <= nb; i++) if (split(b[i], f, " ") == 2) pre[f[1]] = f[2]
      na = split(ENVIRON["SCN_AFTER"], a, "\n"); out = ""
      for (i = 1; i <= na; i++) {
        if (split(a[i], f, " ") != 2) continue
        d = f[2] - ((f[1] in pre) ? pre[f[1]] : 0)
        if (d == 0) continue
        lab = f[1]; sub(/^[^{]*/, "", lab); if (lab == "") lab = "{}"
        out = out (out == "" ? "" : "; ") lab " " (d > 0 ? "+" : "") d
      }
      print (out == "" ? "no outcome moved" : out)
    }' || die "scn_decision_delta: cannot compare the decision outcomes"
}

scn_required() {
  [ "$#" -eq 2 ] || die "usage: scn_required <name> <pass|fail|inconclusive>"
  case "$2" in pass|fail|inconclusive) ;; *) die "scn_required: '$2' is not pass, fail or inconclusive" ;; esac
  _SCN_REQ_NAMES+=("$1"); _SCN_REQ_VERDICTS+=("$2")
}

scn_finding() {
  [ "$#" -eq 2 ] && [ -n "$2" ] || die "usage: scn_finding <name> <disposition>"
  _SCN_FIND_NAMES+=("$1"); _SCN_FIND_DISPS+=("$2")
}

scn_observation() {
  [ "$#" -eq 2 ] && [ -n "$2" ] || die "usage: scn_observation <name> <what was observed>"
  _SCN_OBS_NAMES+=("$1"); _SCN_OBS_DISPS+=("$2")
}

scn_summary() {
  local i n="${#_SCN_REQ_NAMES[@]}" bad=0
  [ "$n" -gt 0 ] || die "scn_summary: no required check was recorded"
  [ -n "${KINFERENCE_VERSION:-}" ] || die "scn_summary: KINFERENCE_VERSION is not set; source the demo's pins.env first"
  printf '== summary (Kinference %s; timings are simulated)\n' "$KINFERENCE_VERSION"
  for (( i = 0; i < n; i++ )); do
    printf 'required check: %s: %s\n' "${_SCN_REQ_NAMES[$i]}" "${_SCN_REQ_VERDICTS[$i]}"
    if [ "${_SCN_REQ_VERDICTS[$i]}" != pass ]; then bad=$(( bad + 1 )); fi
  done
  for i in ${_SCN_FIND_NAMES[@]+"${!_SCN_FIND_NAMES[@]}"}; do
    printf 'capability finding: %s: %s\n' "${_SCN_FIND_NAMES[$i]}" "${_SCN_FIND_DISPS[$i]}"
  done
  for i in ${_SCN_OBS_NAMES[@]+"${!_SCN_OBS_NAMES[@]}"}; do
    printf 'observation (not scored): %s: %s\n' "${_SCN_OBS_NAMES[$i]}" "${_SCN_OBS_DISPS[$i]}"
  done
  if [ "$bad" -eq 0 ]; then
    printf 'result: all %s required check(s) passed (findings are reported, never scored)\n' "$n"
    return 0
  fi
  printf 'result: %s of %s required check(s) did not pass (inconclusive is not a pass)\n' "$bad" "$n"
  return 1
}
