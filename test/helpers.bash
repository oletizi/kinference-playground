REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
export REPO_ROOT

# Assertions that fail a test from any line. Under bash 3.2 (macOS /bin/bash,
# which bats uses via /usr/bin/env bash there) a failing [[ ... ]] or "! cmd"
# fails a test only as its last line, so tests use these helpers for text
# checks; plain [ ... ] tests do fail from any line and are kept.

# assert_output_has <text>: fail unless $output contains <text> literally.
assert_output_has() {
  case "$output" in *"$1"*) return 0 ;; esac
  printf 'expected output to contain: %s\noutput was:\n%s\n' "$1" "$output" >&2
  return 1
}

# assert_status <n>: fail unless the last run's $status is <n>.
assert_status() {
  [ "$status" -eq "$1" ] && return 0
  printf 'expected status %s, got %s; output was:\n%s\n' "$1" "$status" "$output" >&2
  return 1
}

# assert_eq <expected> <actual>: fail unless the two strings are equal.
assert_eq() {
  [ "$1" = "$2" ] && return 0
  printf 'expected: %s\nactual:   %s\n' "$1" "$2" >&2
  return 1
}

# assert_file <path> / refute_file <path>: fail unless the path does / does not exist.
assert_file() {
  [ -e "$1" ] && return 0
  printf 'expected %s to exist\n' "$1" >&2
  return 1
}
refute_file() {
  [ ! -e "$1" ] && return 0
  printf 'expected %s not to exist\n' "$1" >&2
  return 1
}

# free_port: print a TCP port on 127.0.0.1 that nothing listens on now, so a
# test's port does not collide with a scenario the reader is running.
free_port() {
  python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()' ||
    { echo "free_port: python3 could not pick a free port (the test suite needs python3)" >&2; return 1; }
}

# Fixture answers for the stubs in test/stubs (see fixture-stub.bash).
# reply <tool> <argv-without-context> <body>: the stub prints <body> for that call.
reply() {
  local key="$2"
  mkdir -p "$STUB_FIXTURES/$1"
  printf '%s\n' "$3" > "$STUB_FIXTURES/$1/${key//\//%}"
}

# reply_nth <n> <tool> <argv-without-context> <body>: the n-th such call gets <body>.
reply_nth() {
  local key="$3"
  mkdir -p "$STUB_FIXTURES/$2"
  printf '%s\n' "$4" > "$STUB_FIXTURES/$2/${key//\//%}.$1"
}

# reply_rc <tool> <argv-without-context> <status>: that call exits with <status>.
reply_rc() {
  local key="$2"
  mkdir -p "$STUB_FIXTURES/$1"
  printf '%s\n' "$3" > "$STUB_FIXTURES/$1/${key//\//%}.rc"
}

# reply_err <tool> <argv-without-context> <text>: that call prints <text> to stderr.
reply_err() {
  local key="$2"
  mkdir -p "$STUB_FIXTURES/$1"
  printf '%s\n' "$3" > "$STUB_FIXTURES/$1/${key//\//%}.err"
}

# reply_nth_rc <n> <tool> <argv-without-context> <status>: the n-th such call exits with <status>.
reply_nth_rc() {
  local key="$3"
  mkdir -p "$STUB_FIXTURES/$2"
  printf '%s\n' "$4" > "$STUB_FIXTURES/$2/${key//\//%}.$1.rc"
}

# refute_log <regex>: fail if any line of STUB_CALL_LOG matches. A plain
# "! grep" does not fail a bats test unless it is the last line.
refute_log() {
  if grep -E -- "$1" "$STUB_CALL_LOG"; then
    echo "unexpected call(s) matching: $1" >&2
    return 1
  fi
}

# assert_log <regex>: fail unless some line of STUB_CALL_LOG matches.
assert_log() {
  grep -E -q -- "$1" "$STUB_CALL_LOG" && return 0
  printf 'expected a call matching: %s\ncalls were:\n%s\n' "$1" "$(cat "$STUB_CALL_LOG")" >&2
  return 1
}

# assert_output_lacks <text>: fail if $output contains <text> literally.
assert_output_lacks() {
  case "$output" in *"$1"*)
    printf 'expected output not to contain: %s\noutput was:\n%s\n' "$1" "$output" >&2
    return 1 ;;
  esac
}
