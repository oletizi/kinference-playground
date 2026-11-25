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

# assert_output_lacks <text>: fail if $output contains <text> literally.
assert_output_lacks() {
  case "$output" in *"$1"*)
    printf 'expected output not to contain: %s\noutput was:\n%s\n' "$1" "$output" >&2
    return 1 ;;
  esac
}
