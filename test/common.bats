load helpers

run_common() {
  bash -c "source '$REPO_ROOT/lib/common.sh'; $1"
}

@test "need with a missing tool exits 1 and names it" {
  run run_common 'need no-such-tool-xyz'
  [ "$status" -eq 1 ]
  [[ "$output" == *"no-such-tool-xyz"* ]]
}

@test "need names every missing tool" {
  run run_common 'need no-such-a no-such-b'
  [ "$status" -eq 1 ]
  [[ "$output" == *"no-such-a"* ]]
  [[ "$output" == *"no-such-b"* ]]
}

@test "need succeeds when tools exist" {
  run run_common 'need bash ls'
  [ "$status" -eq 0 ]
}

@test "die prints to stderr and exits 1" {
  run bash -c "source '$REPO_ROOT/lib/common.sh'; die boom-message 2>&1 >/dev/null"
  [ "$status" -eq 1 ]
  [[ "$output" == *"boom-message"* ]]
}

@test "die writes nothing to stdout" {
  run bash -c "source '$REPO_ROOT/lib/common.sh'; die boom-message 2>/dev/null"
  [ "$status" -eq 1 ]
  [ -z "$output" ]
}

@test "log writes to stderr" {
  run bash -c "source '$REPO_ROOT/lib/common.sh'; log hello-log 2>&1 >/dev/null"
  [ "$status" -eq 0 ]
  [[ "$output" == *"hello-log"* ]]
}
