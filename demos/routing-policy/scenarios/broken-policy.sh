#!/usr/bin/env bash
# broken-policy: kinfctl check against deliberate mistakes, with kinfctl's
# own diagnostics printed as it wrote them. Run it with: just demo routing-policy run broken-policy
#
# Each file in policies/mistakes/ is checked against the installed pool (the
# pool context is what lets kinfctl see a model name no destination serves).
# The required check for each file: kinfctl flags it, that is policy_check
# exits 1 and kinfctl printed its own E (error) or W (warning) finding lines.
# The report quotes kinfctl's own error and warning counts.
# kinfctl accepting the file (0) fails the check; a file kinfctl could not
# check (2) or a playground error (3) is inconclusive, with the reason.
#
# This scenario sends no requests, so it opens no port-forwards.
#
# Usage: broken-policy.sh <kube-context>

source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/prelude.sh"
trap scn_cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

MISTAKES=(policies/mistakes/unknown-model.yaml policies/mistakes/missing-local-backend.yaml)

scn_header broken-policy "$SCN_CTX"
for f in "${MISTAKES[@]}"; do
  echo "-- kinfctl check $f, against pool $POLICY_POOL (context $SCN_CTX); kinfctl's output follows unchanged"
  rc=0
  out="$(policy_check "$f" "$SCN_CTX" 2>&1)" || rc=$?
  printf '%s\n' "$out"
  v="$(scn_rejection_verdict "$rc" "$out")" || exit 1
  case "$rc:$v" in
    0:*) reason="kinfctl found nothing to fix: it accepted a broken policy" ;;
    1:pass)
      # kinfctl's own count line, e.g. "... 0 error(s), 1 warning(s)".
      counts="$(grep -Eo '[0-9]+ error\(s\), [0-9]+ warning\(s\)' <<<"$out" | tail -n 1)" || counts=""
      if [ -n "$counts" ]; then
        reason="flagged by kinfctl (exit 1; kinfctl counted $counts)"
      else
        reason="flagged by kinfctl (exit 1; kinfctl printed no count line)"
      fi ;;
    1:*) reason="policy_check exited 1 but kinfctl printed no E or W finding line, so the output does not show kinfctl flagging it" ;;
    2:*) reason="kinfctl could not check the input (exit 2), so the file was not checked" ;;
    3:*) reason="the playground could not run the check (exit 3; see the [error] line above)" ;;
    *) reason="policy_check exited $rc, which is none of 0, 1, 2 or 3" ;;
  esac
  echo "[$v] $f: expected kinfctl to flag it; $reason"
  scn_required "broken-policy: kinfctl check flags $f" "$v"
done

rc=0
scn_summary || rc=$?
exit "$rc"
