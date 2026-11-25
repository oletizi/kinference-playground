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
