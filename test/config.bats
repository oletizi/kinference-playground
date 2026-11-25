REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
export REPO_ROOT
load helpers

setup() {
  DEMO="$BATS_TEST_TMPDIR/demo"
  mkdir -p "$DEMO"
}

# write_cfg <lines...>: write config.local.env in the temp demo dir.
write_cfg() {
  printf '%s\n' "$@" > "$DEMO/config.local.env"
}

# run_cfg: load the config in a fresh shell, then run the given command.
run_cfg() {
  run bash -c "source '$REPO_ROOT/lib/common.sh'; source '$REPO_ROOT/lib/config.sh'; config_load '$DEMO'; ${1:-:}" 2>&1
}

lima_cfg() {
  write_cfg PROVIDER=lima KUBE_CONTEXT= VM_NAME=pg VM_CPUS=4 VM_MEMORY=8GiB \
    VM_DISK=40GiB LIBVIRT_HOST= GATEWAY_LOCAL_PORT=8080 NAMESPACE=ns "$@"
}

@test "missing config.local.env dies naming the file" {
  run_cfg
  [ "$status" -eq 1 ]
  [[ "$output" == *"config.local.env"* ]]
}

@test "unknown PROVIDER dies naming PROVIDER and allowed values" {
  lima_cfg PROVIDER=docker
  run_cfg
  [ "$status" -eq 1 ]
  [[ "$output" == *"PROVIDER"* ]]
  [[ "$output" == *"lima"* && "$output" == *"libvirt"* && "$output" == *"existing"* ]]
}

@test "existing without KUBE_CONTEXT dies naming it" {
  write_cfg PROVIDER=existing KUBE_CONTEXT= GATEWAY_LOCAL_PORT=8080 NAMESPACE=ns
  run_cfg
  [ "$status" -eq 1 ]
  [[ "$output" == *"KUBE_CONTEXT"* ]]
}

@test "existing does not require VM_* keys" {
  write_cfg PROVIDER=existing KUBE_CONTEXT=my-ctx GATEWAY_LOCAL_PORT=8080 NAMESPACE=ns
  run_cfg 'config_print'
  [ "$status" -eq 0 ]
  [[ "$output" == *"KUBE_CONTEXT=my-ctx"* ]]
  [[ "$output" == *"VM_NAME="* ]]
}

@test "a CHANGE_ME value dies naming its key" {
  lima_cfg VM_NAME=CHANGE_ME
  run_cfg
  [ "$status" -eq 1 ]
  [[ "$output" == *"VM_NAME"* ]]
  [[ "$output" == *"CHANGE_ME"* ]]
}

@test "an empty required key dies naming it" {
  lima_cfg NAMESPACE=
  run_cfg
  [ "$status" -eq 1 ]
  [[ "$output" == *"NAMESPACE"* ]]
}

@test "libvirt requires LIBVIRT_HOST defined but empty is valid" {
  lima_cfg PROVIDER=libvirt LIBVIRT_HOST=
  run_cfg 'config_print'
  [ "$status" -eq 0 ]
  [[ "$output" == *"LIBVIRT_HOST="* ]]
}

@test "libvirt with LIBVIRT_HOST undefined dies naming it" {
  write_cfg PROVIDER=libvirt VM_NAME=pg VM_CPUS=4 VM_MEMORY=8GiB VM_DISK=40GiB \
    GATEWAY_LOCAL_PORT=8080 NAMESPACE=ns
  run_cfg
  [ "$status" -eq 1 ]
  [[ "$output" == *"LIBVIRT_HOST"* ]]
}

@test "libvirt LIBVIRT_HOST=CHANGE_ME dies" {
  lima_cfg PROVIDER=libvirt LIBVIRT_HOST=CHANGE_ME
  run_cfg
  [ "$status" -eq 1 ]
  [[ "$output" == *"LIBVIRT_HOST"* ]]
}

@test "VM_CPUS must be a positive integer" {
  lima_cfg VM_CPUS=four
  run_cfg
  [ "$status" -eq 1 ]
  [[ "$output" == *"VM_CPUS"* ]]
  lima_cfg VM_CPUS=0
  run_cfg
  [ "$status" -eq 1 ]
  [[ "$output" == *"VM_CPUS"* ]]
}

@test "GATEWAY_LOCAL_PORT must be an integer in 1-65535" {
  for bad in abc 0 65536 -1; do
    lima_cfg GATEWAY_LOCAL_PORT=$bad
    run_cfg
    [ "$status" -eq 1 ]
    [[ "$output" == *"GATEWAY_LOCAL_PORT"* ]]
  done
}

@test "valid lima config prints every key in fixed order" {
  lima_cfg
  run_cfg 'config_print'
  [ "$status" -eq 0 ]
  expected=$'PROVIDER=lima\nKUBE_CONTEXT=\nVM_NAME=pg\nVM_CPUS=4\nVM_MEMORY=8GiB\nVM_DISK=40GiB\nLIBVIRT_HOST=\nGATEWAY_LOCAL_PORT=8080\nNAMESPACE=ns'
  [ "$output" = "$expected" ]
}

@test "config.example.env is valid for the default lima provider" {
  cp "$REPO_ROOT/demos/routing-policy/config.example.env" "$DEMO/config.local.env"
  run_cfg 'config_print'
  [ "$status" -eq 0 ]
  [[ "$output" == *"PROVIDER=lima"* ]]
  [[ "$output" == *"VM_NAME=kinference-playground"* ]]
  [[ "$output" == *"GATEWAY_LOCAL_PORT=8080"* ]]
}

@test "config_print dies if config_load was not called" {
  run bash -c "source '$REPO_ROOT/lib/common.sh'; source '$REPO_ROOT/lib/config.sh'; config_print" 2>&1
  [ "$status" -eq 1 ]
  [[ "$output" == *"config_load"* ]]
}

@test "config.example.env with PROVIDER=existing dies naming KUBE_CONTEXT" {
  cp "$REPO_ROOT/demos/routing-policy/config.example.env" "$DEMO/config.local.env"
  printf 'PROVIDER=existing\n' >> "$DEMO/config.local.env"
  run_cfg
  [ "$status" -eq 1 ]
  [[ "$output" == *"KUBE_CONTEXT"* ]]
}

@test "VM_MEMORY and VM_DISK must be <n>GiB" {
  for bad in 8 8GB 8gib 0GiB 8.5GiB; do
    lima_cfg VM_MEMORY=$bad
    run_cfg
    [ "$status" -eq 1 ]
    [[ "$output" == *"VM_MEMORY"* && "$output" == *"GiB"* ]]
    lima_cfg VM_DISK=$bad
    run_cfg
    [ "$status" -eq 1 ]
    [[ "$output" == *"VM_DISK"* ]]
  done
}
