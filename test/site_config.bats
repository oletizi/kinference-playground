load helpers

# The docs site in site/ is built by Netlify from netlify.toml at the repo
# root. These tests pin the build settings and the Node floor, and check that
# the pages the sync script generates are never committed.

NETLIFY_TOML="$REPO_ROOT/netlify.toml"
SITE_PKG="$REPO_ROOT/site/package.json"
GEN_DIR="site/src/content/docs/demos/routing-policy"
ASTRO_CONFIG="$REPO_ROOT/site/astro.config.mjs"
DEMO_ROUTES="$REPO_ROOT/site/src/components/DemoRoutes.astro"

# demo_dirs: every directory under demos/, one name per line.
demo_dirs() {
  find "$REPO_ROOT/demos" -mindepth 1 -maxdepth 1 -type d -exec basename {} \; | sort
}

@test "netlify.toml sets base, command, publish and Node 22" {
  run cat "$NETLIFY_TOML"
  assert_status 0 || return 1
  assert_output_has 'base = "site"' || return 1
  assert_output_has 'command = "npm run build"' || return 1
  assert_output_has 'publish = "dist"' || return 1
  assert_output_has 'NODE_VERSION = "22"' || return 1
}

@test "netlify.toml rebuilds on site, demos or base changes" {
  run cat "$NETLIFY_TOML"
  assert_status 0 || return 1
  assert_output_has "ignore = \"git diff --quiet \$CACHED_COMMIT_REF \$COMMIT_REF -- ':(top)site' ':(top)demos' ':(top)base'\"" || return 1
}

@test "site/package.json requires Node 22.23.4 or newer" {
  run jq -r .engines.node "$SITE_PKG"
  assert_status 0 || return 1
  assert_eq ">=22.23.4" "$output" || return 1
}

@test "site/package.json pins astro 7.4.13 or newer" {
  run jq -r .dependencies.astro "$SITE_PKG"
  assert_status 0 || return 1
  assert_eq "^7.4.13" "$output" || return 1
}

@test "generated pages are git-ignored" {
  for page in walkthrough production-notes concepts reference; do
    run git -C "$REPO_ROOT" check-ignore -q "$GEN_DIR/$page.md"
    assert_status 0 || return 1
  done
}

@test "every demo has a sidebar group" {
  run cat "$ASTRO_CONFIG"
  assert_status 0 || return 1
  for demo in $(demo_dirs); do
    assert_output_has "'demos/$demo/overview'" || return 1
    assert_output_has "'demos/$demo/walkthrough'" || return 1
    if [ -e "$REPO_ROOT/demos/$demo/PRODUCTION-NOTES.md" ]; then
      assert_output_has "'demos/$demo/production-notes'" || return 1
    fi
    assert_file "$REPO_ROOT/site/src/content/docs/demos/$demo/overview.md" || return 1
  done
}

@test "landing lists one row per demo" {
  rows=$(grep -c "href: '/demos/[a-z-]*/overview/'" "$DEMO_ROUTES")
  assert_eq "$(demo_dirs | wc -l | tr -d ' ')" "$rows" || return 1
  run cat "$DEMO_ROUTES"
  for demo in $(demo_dirs); do
    assert_output_has "href: '/demos/$demo/overview/'" || return 1
    assert_output_has "href: '/demos/$demo/walkthrough/'" || return 1
  done
}
