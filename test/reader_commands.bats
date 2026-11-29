load helpers

# Messages that tell the reader what to type name a recipe that exists:
# every demo recipe runs as `just demo <demo> <recipe>` from the playground
# root. There is no root `config` or `run` recipe.

setup() {
  WORK="$(mktemp -d)"
  PG="$(cd "$WORK" && pwd -P)/pg"
  mkdir -p "$PG"
  cp -R "$REPO_ROOT/lib" "$PG/lib"
  cp -R "$REPO_ROOT/base" "$PG/base"
  cp -R "$REPO_ROOT/demos" "$PG/demos"
  cp -R "$REPO_ROOT/scripts" "$PG/scripts"
}
teardown() { rm -rf "$WORK"; }

demo_names() {
  local d
  for d in "$REPO_ROOT"/demos/*/; do basename "$d"; done
}

@test "a missing config names the demo's own config recipe" {
  command -v just > /dev/null || skip "just is not installed"
  local name n=0
  for name in $(demo_names); do
    n=$((n + 1))
    run env -u INSTALL_DEMO_DIR just --justfile "$PG/demos/$name/Justfile" \
      --working-directory "$PG/demos/$name" status
    assert_status 1 || return 1
    assert_output_has "[error] config.local.env not found in $PG; run 'just demo $name config' from the playground root to create it from base/config.example.env" || return 1
    assert_output_lacks "'just config'" || return 1
  done
  [ "$n" -ge 5 ] || return 1
}

@test "an unknown scenario names the demo's own run recipe" {
  command -v just > /dev/null || skip "just is not installed"
  local name
  for name in $(demo_names); do
    run just --justfile "$PG/demos/$name/Justfile" --working-directory "$PG/demos/$name" run no-such
    assert_status 1 || return 1
    assert_output_has "(just demo $name run <scenario>)" || return 1
    assert_output_lacks "(just run <scenario>)" || return 1
  done
}

@test "a scenario run without a context names the demo's own run recipe" {
  local name
  printf '%s\n' PROVIDER=existing KUBE_CONTEXT=some-context GATEWAY_LOCAL_PORT=8080 \
    NAMESPACE=kpg > "$PG/config.local.env"
  for name in $(demo_names); do
    run env -u INSTALL_DEMO_DIR bash -c "source '$PG/demos/$name/scenarios/prelude.sh'"
    assert_status 1 || return 1
    assert_output_has "(run it with: just demo $name run <scenario>)" || return 1
  done
}

@test "no script or library names a root config or run recipe" {
  local hits
  hits="$(grep -rnE "just (config|run)( |'|\)|$)" "$REPO_ROOT/lib" "$REPO_ROOT/demos" "$REPO_ROOT/scripts" "$REPO_ROOT/base" || true)"
  [ -z "$hits" ] || { printf 'names a recipe that does not exist:\n%s\n' "$hits" >&2; return 1; }
}
