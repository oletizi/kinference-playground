load helpers

# `just demo routing-policy default` lists the demo's targets with one line
# each. just shows only the comment line directly above a recipe, so that line
# must say what the target does.

DEMO_JUSTFILE="$REPO_ROOT/demos/routing-policy/Justfile"

# help_line <recipe>: the line `just --list` prints for <recipe>.
help_line() {
  just --justfile "$DEMO_JUSTFILE" --list | grep -E "^ +$1( |$)"
}

@test "the run target's help line says it runs a scenario and names the scenarios" {
  run help_line run
  assert_status 0 || return 1
  assert_output_has "Run one scenario (busy-copies, cache-vs-load or broken-policy)" || return 1
}

@test "the policy-check target's help line says what it checks" {
  run help_line policy-check
  assert_status 0 || return 1
  assert_output_has "Check a policy file with kinfctl" || return 1
}
