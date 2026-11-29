#!/usr/bin/env bash
# Check results and the cache finding. Source this (after lib/common.sh); do
# not execute. Pure: no cluster access. Inputs are the JSON lines `send`
# prints (lib/scenario.sh): {id, request_id, status, destination, rule, pod,
# model, models, text}, where destination is copy-a, copy-b, provider, a
# demo simulator's name, none (refused, or no worker set serves the model:
# Kinference picked no destination) or unknown (no per-request evidence).
#
#   check_result <expect> <actual-json> <settle-state>
#       pass | fail | inconclusive, for a required check. <expect> is
#       copy-a, copy-b, provider, local (either copy), refused:<rule> (HTTP
#       403 naming <rule>), served:<sim>[,<sim>...] (a 200 from one of these
#       simulators) or no-workers:<model> (Kinference's 503 "no workers
#       serve model `<model>`", naming no pod; a 503 without that text is
#       inconclusive). <settle-state> is the queue state around the
#       probe: settled, changed, timeout, or none for a step with no queue
#       precondition. changed or timeout is inconclusive whatever happened:
#       the step did not test what it meant to. A destination without
#       evidence (unknown) is inconclusive, never a pass; so is a 403 whose
#       body named no rule we could parse, for a refused:<rule> expectation.
#
#   classify_model_field <alias> <upstream|-> <models-json>
#       what the response's model fields (send's models) name, for a request
#       by <alias> served by a worker set whose upstream model is <upstream>
#       ("-": the serving worker set is not known). A finding's disposition:
#       never scored.
#
#   classify_cache_finding <step1-json> <step2-json> <membership-unchanged:yes|no> <preconditions:verified|unverified>
#       The "cache steered the choice" capability finding (cache-vs-load
#       steps 1 and 2: A warm then B warm). demonstrated only if step 1 went
#       to copy-a and step 2 to copy-b, membership unchanged and every warm
#       and reset verified; inconclusive if either destination is unknown,
#       membership changed or a precondition is unverified; otherwise
#       not-demonstrated. The destinations alone never establish the
#       preconditions, and an always-pick-A trace is never demonstrated.

# _fnd_destination <json> <what>: the destination field; die unless <json>
# is a send result. A missing field is missing evidence: unknown.
_fnd_destination() {
  local d
  d="$(jq -er 'if type == "object" and has("status") then (.destination // "unknown") else error("no status") end' <<<"$1" 2>/dev/null)" ||
    die "$2: '$1' is not a send result (a JSON object with status and destination)"
  printf '%s\n' "$d"
}

check_result() {
  local expect="${1:-}" actual="${2:-}" settle="${3:-}" dest status rule text
  [ "$#" -eq 3 ] || die "usage: check_result <expect> <actual-json> <settle-state>"
  case "$expect" in
    copy-a|copy-b|provider|local|refused:?*|served:?*|no-workers:?*) ;;
    *) die "check_result: expectation '$expect' is not one of copy-a, copy-b, provider, local, refused:<rule>, served:<sim>[,<sim>...], no-workers:<model>" ;;
  esac
  case "$settle" in
    settled|none) ;;
    changed|timeout) dest="$(_fnd_destination "$actual" check_result)" || exit 1; echo inconclusive; return 0 ;;
    *) die "check_result: settle state '$settle' is not one of settled, changed, timeout, none" ;;
  esac
  dest="$(_fnd_destination "$actual" check_result)" || exit 1
  status="$(jq -r '.status' <<<"$actual")" || die "check_result: cannot read the status of '$actual'"
  rule="$(jq -r '.rule // ""' <<<"$actual")" || die "check_result: cannot read the rule of '$actual'"

  case "$expect" in
    refused:*)
      # A 403 that names the expected rule passes; a 403 naming another rule,
      # or a served request, fails. A 403 whose body named no rule we could
      # read is inconclusive: the evidence did not parse (send logs the body).
      if [ "$status" = 403 ] && [ "$rule" = "${expect#refused:}" ]; then
        echo pass
      elif [ "$status" = 403 ] && [ -z "$rule" ]; then
        echo inconclusive
      else
        echo fail
      fi
      return 0 ;;
    no-workers:*)
      # Kinference's 503 for exactly this model passes; any other 503 is
      # evidence that did not parse (send logs the body); a non-503 fails.
      text="$(jq -r '.text // ""' <<<"$actual")" || die "check_result: cannot read the text of '$actual'"
      if [ "$status" != 503 ]; then echo fail
      elif [ "$dest" != none ] || [ -z "$text" ]; then echo inconclusive
      elif [ "$text" = "no workers serve model \`${expect#no-workers:}\`" ]; then echo pass
      else echo fail; fi
      return 0 ;;
  esac
  if [ "$status" != 200 ]; then echo fail; return 0; fi
  case "$expect" in
    served:*)
      if [ "$dest" = unknown ]; then echo inconclusive
      elif [[ ",${expect#served:}," == *",$dest,"* ]]; then echo pass
      else echo fail; fi
      return 0 ;;
  esac
  case "$dest" in
    unknown) echo inconclusive ;;
    copy-a|copy-b) if [ "$expect" = local ] || [ "$expect" = "$dest" ]; then echo pass; else echo fail; fi ;;
    *) if [ "$expect" = "$dest" ]; then echo pass; else echo fail; fi ;;
  esac
}

classify_model_field() {
  local alias="${1:-}" up="${2:-}" ms n names
  [ "$#" -eq 3 ] && [ -n "$alias" ] && [ -n "$up" ] || die "usage: classify_model_field <alias> <upstream|-> <models-json>"
  ms="$(jq -c 'if type == "array" then . else error("not an array") end' <<<"$3" 2>/dev/null)" ||
    die "classify_model_field: '$3' is not a JSON array of model names"
  n="$(jq 'length' <<<"$ms")" || die "classify_model_field: cannot read '$3'"
  names="$(jq -r 'join(", ")' <<<"$ms")" || die "classify_model_field: cannot read '$3'"
  if [ "$n" = 0 ]; then echo "not shown: the response carried no model field"
  elif [ "$n" = 1 ] && [ "$names" = "$alias" ]; then echo "names the alias $alias it was asked for"
  elif [ "$up" = - ]; then echo "names $names; the serving worker set is not known, so it cannot be compared with an upstream model"
  elif [ "$n" = 1 ] && [ "$names" = "$up" ]; then echo "names the upstream model $up, not the alias $alias"
  else echo "names $names (neither the alias $alias nor the upstream model $up)"; fi
}

classify_cache_finding() {
  local s1 s2 members="${3:-}" pre="${4:-}"
  [ "$#" -eq 4 ] || die "usage: classify_cache_finding <step1-json> <step2-json> <membership-unchanged:yes|no> <preconditions:verified|unverified>"
  case "$members" in yes|no) ;; *) die "classify_cache_finding: membership-unchanged must be yes or no, not '$members'" ;; esac
  case "$pre" in verified|unverified) ;; *) die "classify_cache_finding: preconditions must be verified or unverified, not '$pre'" ;; esac
  s1="$(_fnd_destination "$1" "classify_cache_finding step 1")" || exit 1
  s2="$(_fnd_destination "$2" "classify_cache_finding step 2")" || exit 1

  if [ "$s1" = unknown ] || [ "$s2" = unknown ] || [ "$members" = no ] || [ "$pre" = unverified ]; then
    echo inconclusive
  elif [ "$s1" = copy-a ] && [ "$s2" = copy-b ]; then
    echo demonstrated
  else
    echo not-demonstrated
  fi
}
