load helpers

# lib/paths.sh: the playground's shared layout. Every demo shares base/
# (cluster/, manifests/, values/, pins.env, config.example.env), and the
# reader's config.local.env and .state/ sit at the playground root, so a
# reader who ran one demo runs another without running cluster-up again.

setup() { WORK="$(mktemp -d)"; }
teardown() { rm -rf "$WORK"; }

# paths <shell>: run with lib/paths.sh loaded.
paths() {
  run bash -c "source '$REPO_ROOT/lib/common.sh'; source '$REPO_ROOT/lib/paths.sh'; $1"
}

@test "pg_root is the repository root" {
  paths 'pg_root'
  assert_status 0 || return 1
  assert_eq "$REPO_ROOT" "$output" || return 1
  # The same root from any working directory.
  paths "cd '$WORK' && pg_root"
  assert_status 0 || return 1
  assert_eq "$REPO_ROOT" "$output" || return 1
  paths 'pg_state_dir'
  assert_status 0 || return 1
  assert_eq "$REPO_ROOT/.state" "$output" || return 1
}

@test "pg_base_dir holds cluster manifests values and pins" {
  local base f
  paths 'pg_base_dir'
  assert_status 0 || return 1
  assert_eq "$REPO_ROOT/base" "$output" || return 1
  base="$output"
  for f in cluster/install-k3s.sh cluster/lima.yaml.tmpl \
    manifests/copy.yaml.tmpl manifests/gateway.yaml.tmpl manifests/pool.yaml.tmpl \
    manifests/provider-standin.yaml.tmpl values/kinference.yaml pins.env config.example.env; do
    assert_file "$base/$f" || return 1
  done
  # Nothing shared is left behind in the demo.
  for f in cluster manifests values pins.env config.example.env; do
    refute_file "$REPO_ROOT/demos/routing-policy/$f" || return 1
  done
}

@test "old per-demo config is refused with a move instruction" {
  local demo="$WORK/demo"
  mkdir -p "$demo"
  paths "pg_refuse_old_layout '$demo'; echo clean"
  assert_status 0 || return 1
  assert_eq "clean" "$output" || return 1

  : > "$demo/config.local.env"
  paths "pg_refuse_old_layout '$demo'; echo clean"
  assert_status 1 || return 1
  assert_output_lacks "clean" || return 1
  assert_eq "[error] found $demo/config.local.env from an earlier playground layout; move config.local.env and .state/ to the playground root ($REPO_ROOT) and rerun" "$output" || return 1

  rm "$demo/config.local.env"; mkdir "$demo/.state"
  paths "pg_refuse_old_layout '$demo'; echo clean"
  assert_status 1 || return 1
  assert_eq "[error] found $demo/.state from an earlier playground layout; move config.local.env and .state/ to the playground root ($REPO_ROOT) and rerun" "$output" || return 1

  # A relative demo directory is named by its full path.
  run bash -c "cd '$demo' && source '$REPO_ROOT/lib/common.sh' && source '$REPO_ROOT/lib/paths.sh' && pg_refuse_old_layout ."
  assert_status 1 || return 1
  assert_output_has "found $(cd "$demo" && pwd)/.state from an earlier playground layout" || return 1
}

@test "another demo's recipe refuses routing-policy's old config and state" {
  # Before the move, config.local.env and .state/ could only sit in
  # demos/routing-policy/; every demo's recipes must find them there.
  local pg f msg
  pg="$(cd "$WORK" && pwd -P)/pg"
  mkdir -p "$pg/demos"
  cp -R "$REPO_ROOT/lib" "$pg/lib"
  cp -R "$REPO_ROOT/base" "$pg/base"
  cp -R "$REPO_ROOT/demos/provider-burst" "$pg/demos/provider-burst"
  cp -R "$REPO_ROOT/demos/routing-policy" "$pg/demos/routing-policy"
  for f in config.local.env .state; do
    rm -rf "$pg/demos/routing-policy/config.local.env" "$pg/demos/routing-policy/.state"
    if [ "$f" = .state ]; then mkdir "$pg/demos/routing-policy/.state"; else
      printf 'PROVIDER=libvirt\n' > "$pg/demos/routing-policy/config.local.env"; fi
    msg="[error] found $pg/demos/routing-policy/$f from an earlier playground layout; move config.local.env and .state/ to the playground root ($pg) and rerun"
    run just --justfile "$pg/demos/provider-burst/Justfile" \
      --working-directory "$pg/demos/provider-burst" config
    assert_status 1 || return 1
    assert_output_has "$msg" || return 1
    assert_output_lacks "PROVIDER" || return 1
    refute_file "$pg/config.local.env" || return 1
    # A scenario's prelude refuses the same way.
    run env -u INSTALL_DEMO_DIR bash -c "source '$pg/demos/provider-burst/scenarios/prelude.sh' ctx"
    assert_status 1 || return 1
    assert_eq "$msg" "$output" || return 1
  done
}

@test "second demo sees the first demo's cluster" {
  # A scratch playground: the real lib/ and base/, two demos, one root config.
  local pg="$WORK/pg" a b
  mkdir -p "$pg/demos/one" "$pg/demos/two"
  cp -R "$REPO_ROOT/lib" "$pg/lib"
  cp -R "$REPO_ROOT/base" "$pg/base"
  printf '%s\n' PROVIDER=lima VM_NAME=kinference-playground VM_CPUS=4 VM_MEMORY=8GiB \
    VM_DISK=40GiB GATEWAY_LOCAL_PORT=8080 NAMESPACE=kpg > "$pg/config.local.env"
  local load="source '$pg/lib/common.sh'; source '$pg/lib/config.sh'; source '$pg/lib/prereqs.sh'
    source '$pg/lib/provider.sh'; pg_refuse_old_layout .; config_load \"\$(pg_root)\""
  local k3s=$'apiVersion: v1\nclusters:\n- cluster:\n    server: https://127.0.0.1:6443\n  name: default\ncontexts:\n- context:\n    cluster: default\n    user: default\n  name: default\ncurrent-context: default\nkind: Config\nusers:\n- name: default\n  user: {}'

  # The first demo's cluster-up writes the kubeconfig (the provider's VM
  # side is stubbed: the k3s kubeconfig comes from this test).
  run env -u PROVIDER_DEMO_DIR -u INSTALL_DEMO_DIR -u PINS_FILE bash -c "cd '$pg/demos/one'; $load
    printf '%s\n' \"\$1\" | _provider_write_kubeconfig https://127.0.0.1:16443
    echo \"\$PROVIDER \$(provider_context) \$(provider_kubeconfig)\"" _ "$k3s"
  assert_status 0 || return 1
  a="$(printf '%s\n' "$output" | tail -n 1)"
  assert_eq "lima kinference-playground $pg/.state/kubeconfig" "$a" || return 1

  # The second demo reads the same config and finds the same kubeconfig.
  run env -u PROVIDER_DEMO_DIR -u INSTALL_DEMO_DIR -u PINS_FILE bash -c "cd '$pg/demos/two'; $load
    echo \"\$PROVIDER \$(provider_context) \$(provider_kubeconfig)\"
    grep -c 'current-context: kinference-playground' \"\$(provider_kubeconfig)\""
  assert_status 0 || return 1
  b="$(printf '%s\n' "$output" | head -n 1)"
  assert_eq "$a" "$b" || return 1
  assert_eq "1" "$(printf '%s\n' "$output" | tail -n 1)" || return 1
  refute_file "$pg/demos/one/.state" || return 1
  refute_file "$pg/demos/two/.state" || return 1
}

@test "every demo Justfile recipe refuses the old per-demo layout first" {
  local jf r body first n=0
  for jf in "$REPO_ROOT"/demos/*/Justfile; do
    n=$((n + 1))
    for r in $(just --justfile "$jf" --summary); do
      body="$(just --justfile "$jf" --show "$r")" || return 1
      # The first command line of the recipe (after its name line).
      first="$(printf '%s\n' "$body" | grep -v '^#' | sed -n '2p')"
      case "$first" in
        *"pg_refuse_old_layout ."*) ;;
        *) printf '%s: recipe %s does not start with pg_refuse_old_layout .:\n%s\n' "$jf" "$r" "$body" >&2; return 1 ;;
      esac
    done
  done
  [ "$n" -ge 5 ] || { printf 'expected at least 5 demo Justfiles, found %s\n' "$n" >&2; return 1; }
}
