load helpers

# The READMEs say every command runs from the repository root. Paths a reader
# types must therefore be relative to the root, not to the demo directory.

DEMO_README="$REPO_ROOT/demos/routing-policy/README.md"

# kubeconfig_paths: every KUBECONFIG=<path> value in the demo README.
kubeconfig_paths() {
  grep -o 'KUBECONFIG=[^ `]*' "$DEMO_README" | cut -d= -f2-
}

@test "the demo README shows at least one KUBECONFIG command" {
  run kubeconfig_paths
  assert_status 0 || return 1
  [ -n "$output" ] || { echo "no KUBECONFIG= command found in $DEMO_README" >&2; return 1; }
}

@test "every KUBECONFIG path in the demo README is relative to the repository root" {
  local p
  for p in $(kubeconfig_paths); do
    case "$p" in
      demos/routing-policy/.state/*) ;;
      *) printf 'KUBECONFIG=%s is not relative to the repository root\n' "$p" >&2; return 1 ;;
    esac
  done
}
