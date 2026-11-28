load helpers

# "Listing 1" is the example policy's label in the blog post it came from. In
# the playground it means nothing, so the reader-facing code and docs call it
# "the example policy" and its file is policies/example-policy.yaml.

@test "no reader-facing file calls the example policy Listing 1" {
  run git -C "$REPO_ROOT" grep -n -i -E 'listing[ -_]?1' -- \
    README.md demos lib scripts site/src site/scripts site/README.md site/DESIGN.md site/astro.config.mjs site/.gitignore
  assert_status 1 || return 1
}

@test "the example policy file is policies/example-policy.yaml" {
  assert_file "$REPO_ROOT/demos/routing-policy/policies/example-policy.yaml" || return 1
  refute_file "$REPO_ROOT/demos/routing-policy/policies/listing-1.yaml" || return 1
}
