load helpers

# The docs site in site/ is built by Netlify from netlify.toml at the repo
# root. These tests pin the build settings and the Node floor, and check that
# the pages the sync script generates are never committed.

NETLIFY_TOML="$REPO_ROOT/netlify.toml"
SITE_PKG="$REPO_ROOT/site/package.json"
GEN_DIR="site/src/content/docs/demos/routing-policy"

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
