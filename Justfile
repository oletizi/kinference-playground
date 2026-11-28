set shell := ["bash", "-cu"]

# List available demos
demos:
    @ls -1 demos

# Run a demo target, e.g. `just demo routing-policy config`
demo NAME TARGET *ARGS:
    @just --justfile demos/{{NAME}}/Justfile --working-directory demos/{{NAME}} {{TARGET}} {{ARGS}}

# Run all tests
test:
    bats test/

# Docs site commands run under Node 22.23.5, the floor Astro 7.4 needs.
site_node := "npx -y -p node@22.23.5 -c"

# Build the docs site into site/dist, from a clean cache (Astro keeps rendered pages in .astro/)
site-build:
    cd site && rm -rf .astro dist && {{site_node}} 'npm ci --no-audit --no-fund && npm run build'

# Serve the docs site locally with live reload
site-dev:
    cd site && {{site_node}} 'npm run dev'

# Run the docs site's script tests
site-test:
    cd site && {{site_node}} 'node --test "scripts/*.test.mjs"'
