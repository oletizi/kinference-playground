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

@test "the demo README states the example config's VM sizes" {
  local example="$REPO_ROOT/base/config.example.env" key value
  for key in VM_CPUS VM_MEMORY VM_DISK; do
    value="$(grep "^$key=" "$example" | cut -d= -f2-)"
    [ -n "$value" ] || { echo "no $key= in $example" >&2; return 1; }
    grep -qF "\`$key=$value\`" "$DEMO_README" ||
      { echo "the demo README does not state \`$key=$value\`" >&2; return 1; }
  done
}

@test "every KUBECONFIG path in the demo README is relative to the repository root" {
  local p
  for p in $(kubeconfig_paths); do
    case "$p" in
      .state/*) ;;
      *) printf 'KUBECONFIG=%s is not relative to the repository root\n' "$p" >&2; return 1 ;;
    esac
  done
}

BURST_DIR="$REPO_ROOT/demos/provider-burst"

@test "README names every recipe and the simulated-timings line" {
  local readme="$BURST_DIR/README.md" recipes r
  recipes="$(awk '/^[a-z][a-z-]*( [A-Z]+=[^:]*)?:/ { sub(/[ :].*/, ""); print }' "$BURST_DIR/Justfile")"
  [ -n "$recipes" ] || { echo "no recipes found in $BURST_DIR/Justfile" >&2; return 1; }
  for r in $recipes; do
    grep -qF "just demo provider-burst $r" "$readme" ||
      { echo "the provider-burst README does not name: just demo provider-burst $r" >&2; return 1; }
  done
  grep -qF '**Timings are simulated.**' "$readme" ||
    { echo "the provider-burst README has no simulated-timings line" >&2; return 1; }
}

@test "the provider-burst README says it is a teaching demo and links both production notes" {
  local readme="$BURST_DIR/README.md"
  assert_file "$BURST_DIR/PRODUCTION-NOTES.md" || return 1
  grep -qF 'This is a teaching demo, not a deployment blueprint.' "$readme" || return 1
  grep -qF '](PRODUCTION-NOTES.md)' "$readme" || return 1
  grep -qF '](../routing-policy/PRODUCTION-NOTES.md)' "$readme" || return 1
}

ALIASES_DIR="$REPO_ROOT/demos/model-aliases"

@test "the model-aliases README names every recipe and the simulated-timings line" {
  local readme="$ALIASES_DIR/README.md" recipes r
  recipes="$(awk '/^[a-z][a-z-]*( [A-Z]+=[^:]*)?:/ { sub(/[ :].*/, ""); print }' "$ALIASES_DIR/Justfile")"
  [ -n "$recipes" ] || { echo "no recipes found in $ALIASES_DIR/Justfile" >&2; return 1; }
  for r in $recipes; do
    grep -qF "just demo model-aliases $r" "$readme" ||
      { echo "the model-aliases README does not name: just demo model-aliases $r" >&2; return 1; }
  done
  grep -qF '**Timings are simulated.**' "$readme" ||
    { echo "the model-aliases README has no simulated-timings line" >&2; return 1; }
}

@test "the model-aliases README is a teaching demo linking the shared production notes" {
  local readme="$ALIASES_DIR/README.md"
  grep -qF 'This is a teaching demo, not a deployment blueprint.' "$readme" || return 1
  grep -qF '](../routing-policy/PRODUCTION-NOTES.md)' "$readme" || return 1
  refute_file "$ALIASES_DIR/PRODUCTION-NOTES.md"
}

@test "the model-aliases README says the shared alias's split is not load spreading, quoting Kinference" {
  local readme="$ALIASES_DIR/README.md"
  grep -qF 'Kinference reported: "tokenize failed; picking on load alone"' "$readme" || return 1
  grep -qiF 'not load spreading' "$readme" || return 1
  grep -qF "no workers serve model \`no-such-model\`" "$readme" || return 1
  grep -qF 'routing-policy' "$readme" || return 1
  grep -qF 'fail closed' "$readme" || return 1
}

# site_blurb <demo>: the one-line hook the docs site's landing page gives <demo>
# (the line after `blurb:` in DemoRoutes.astro, matched by its overview link).
site_blurb() {
  awk -v demo="$1" '
    /blurb:/ { getline; b=$0; sub(/^[ \t]*/, "", b); sub(/,$/, "", b); gsub(/^\x27|\x27$/, "", b) }
    index($0, "/demos/" demo "/overview/") { print b; exit }
  ' "$REPO_ROOT/site/src/components/DemoRoutes.astro"
}

@test "top README lists every demo directory" {
  local readme="$REPO_ROOT/README.md" dir name hook
  for dir in "$REPO_ROOT"/demos/*/; do
    name="$(basename "$dir")"
    grep -qE "^\| \[$name\]\(demos/$name/\) \| .+ \|\$" "$readme" ||
      { echo "README.md has no Demos table row for demos/$name/" >&2; return 1; }
    hook="$(site_blurb "$name")"
    [ -n "$hook" ] || { echo "no site hook found for $name in DemoRoutes.astro" >&2; return 1; }
    grep -qF "| $hook |" "$readme" ||
      { echo "README.md row for $name does not use the site's hook: $hook" >&2; return 1; }
  done
  grep -qF 'Run Kinference on one cluster and watch where each request goes' "$readme" ||
    { echo "README.md intro does not match the site hero" >&2; return 1; }
}
