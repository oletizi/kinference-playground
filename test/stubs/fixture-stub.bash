# Shared by the kubectl and helm test stubs. Source it; do not execute.
#
# fixture_stub <tool> <context-flag> <argv>...
#   Appends "<tool> <argv>" as one line to STUB_CALL_LOG, then answers from
#   STUB_FIXTURES/<tool>/<key>, where <key> is the argv with the context flag
#   and its value removed, words joined by single spaces, and every "/"
#   written as "%". A "<key>.rc" file next to it sets the exit status, and a
#   "<key>.err" file is printed to stderr.
#   A "<key>.<n>" file, if present, answers the n-th identical call instead,
#   so an answer can change between calls (calls are counted in <key>.calls);
#   likewise "<key>.<n>.rc" sets the n-th call's exit status, else "<key>.rc".
#   No fixture: print nothing and exit 0 (an empty answer, e.g. "not found"
#   under --ignore-not-found). With "-f -" in argv, stdin is appended to
#   STUB_CALL_LOG.stdin so tests can inspect applied manifests.
#   When the ssh stub runs the call for a remote host (STUB_VIA_SSH set), the
#   logged line starts with "ssh:<host> ".
fixture_stub() {
  local tool="$1" ctxflag="$2" skip=0 a prev="" key file n
  shift 2
  local args=()
  printf '%s%s %s\n' "${STUB_VIA_SSH:+ssh:$STUB_VIA_SSH }" "$tool" "$*" >> "${STUB_CALL_LOG:?STUB_CALL_LOG not set}"
  for a in "$@"; do
    if [ "$skip" = 1 ]; then skip=0; continue; fi
    if [ "$a" = "$ctxflag" ]; then skip=1; continue; fi
    if [ "$prev" = "-f" ] && [ "$a" = "-" ]; then cat >> "$STUB_CALL_LOG.stdin"; fi
    args+=("$a"); prev="$a"
  done
  key="${args[*]}"
  file="${STUB_FIXTURES:?STUB_FIXTURES not set}/$tool/${key//\//%}"
  n=$(( $(cat "$file.calls" 2>/dev/null || echo 0) + 1 ))
  echo "$n" > "$file.calls"
  if [ -f "$file.$n" ]; then cat "$file.$n"; elif [ -f "$file" ]; then cat "$file"; fi
  if [ -f "$file.err" ]; then cat "$file.err" >&2; fi
  if [ -f "$file.$n.rc" ]; then exit "$(cat "$file.$n.rc")"; fi
  if [ -f "$file.rc" ]; then exit "$(cat "$file.rc")"; fi
  exit 0
}
