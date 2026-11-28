load helpers

GOOD_SHA=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
BAD_SHA=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb

setup() {
  WORK="$(mktemp -d)"
  export STUB_CURL_LOG="$WORK/curl.log" STUB_SSH_LOG="$WORK/ssh.log"
  : > "$STUB_CURL_LOG"; : > "$STUB_SSH_LOG"
  FAKEBIN="$WORK/fakebin"; mkdir -p "$FAKEBIN"
  # A pins file whose kinfctl digests are the test's GOOD_SHA.
  PINS="$WORK/pins.env"
  cat > "$PINS" <<EOF
KINFCTL_VERSION=9.9.9
KINFCTL_SHA256_DARWIN_ARM64=$GOOD_SHA
KINFCTL_SHA256_LINUX_AMD64=$GOOD_SHA
KINFCTL_SHA256_LINUX_ARM64=$GOOD_SHA
EOF
  export PINS_FILE="$PINS"
  # prereqs_check checks the platform first; fake a supported one.
  export STUB_UNAME_S=Linux STUB_UNAME_M=x86_64
  export KVM_DEVICE="$WORK/kvm"; : > "$KVM_DEVICE"
}

teardown() { rm -rf "$WORK"; }

# fake_tools <name>...: put do-nothing executables on the fake PATH.
fake_tools() {
  local t
  [ -e "$FAKEBIN/uname" ] || ln -s "$REPO_ROOT/test/stubs/uname" "$FAKEBIN/uname"
  for t in "$@"; do printf '#!/bin/sh\nexit 0\n' > "$FAKEBIN/$t"; chmod +x "$FAKEBIN/$t"; done
  # helm answers `helm version` with STUB_HELM_VERSION (default a Helm 4).
  if [ -e "$FAKEBIN/helm" ]; then
    printf '#!/bin/sh\necho "${STUB_HELM_VERSION:-v4.3.1}"\n' > "$FAKEBIN/helm"
  fi
}

# stubbed <command>: run with the stubs first on PATH.
stubbed() {
  run env PATH="$REPO_ROOT/test/stubs:/usr/bin:/bin" bash -c \
    "source '$REPO_ROOT/lib/common.sh'; source '$REPO_ROOT/lib/prereqs.sh'; $1"
}

# The tools prereqs_check looks for. A test machine may have any of them in
# /usr/bin or /bin (a Linux host with libvirt has virt-install there), so the
# prereqs PATH uses BASEBIN: links to every program in /usr/bin and /bin
# except these. Made once per file.
CHECKED_TOOLS="kubectl helm jq curl just limactl ssh virsh virt-install qemu-img cloud-localds"

setup_file() {
  local d f
  BASEBIN="$(mktemp -d)"
  export BASEBIN
  for d in /usr/bin /bin; do
    for f in "$d"/*; do
      case " $CHECKED_TOOLS " in *" ${f##*/} "*) continue ;; esac
      [ -x "$f" ] && [ ! -e "$BASEBIN/${f##*/}" ] && ln -s "$f" "$BASEBIN/${f##*/}"
    done
  done
  return 0
}

teardown_file() { rm -rf "$BASEBIN"; }

# prereqs <command>: run with only the fake tools (plus system utilities) on PATH.
prereqs() {
  run env PATH="$FAKEBIN:$BASEBIN" bash -c \
    "source '$REPO_ROOT/lib/common.sh'; source '$REPO_ROOT/lib/prereqs.sh'; $1"
}

@test "the prereqs PATH holds no tool prereqs_check looks for unless the test fakes it" {
  local t
  for t in kubectl helm jq curl just limactl ssh virsh virt-install qemu-img cloud-localds; do
    prereqs "command -v $t"
    [ "$status" -ne 0 ] || { echo "$t found outside the fake tools: $output" >&2; return 1; }
  done
}

@test "platform_id maps the three supported platforms" {
  STUB_UNAME_S=Darwin STUB_UNAME_M=arm64 stubbed platform_id
  [ "$status" -eq 0 ]; [ "$output" = darwin-arm64 ]
  STUB_UNAME_S=Linux STUB_UNAME_M=x86_64 stubbed platform_id
  [ "$output" = linux-amd64 ]
  STUB_UNAME_S=Linux STUB_UNAME_M=aarch64 stubbed platform_id
  [ "$output" = linux-arm64 ]
}

@test "platform_id on Darwin x86_64 dies naming it and listing the supported platforms" {
  STUB_UNAME_S=Darwin STUB_UNAME_M=x86_64 stubbed platform_id
  [ "$status" -eq 1 ]
  assert_output_has "Darwin x86_64"
  assert_output_has "darwin-arm64"
  assert_output_has "linux-amd64"
  assert_output_has "linux-arm64"
}

@test "kinfctl_install with matching checksums installs the binary" {
  export STUB_UNAME_S=Linux STUB_UNAME_M=x86_64 STUB_SHA256=$GOOD_SHA \
    STUB_CURL_SHA256_BODY="$GOOD_SHA  kinfctl-9.9.9-linux-amd64" STUB_CURL_BINARY_BODY=fake-binary
  stubbed "kinfctl_install '$WORK/bin'"
  [ "$status" -eq 0 ]
  [ -x "$WORK/bin/kinfctl" ]
  grep -q 'Kinference-AI/kinference-releases/releases/download/v9.9.9/kinfctl-9.9.9-linux-amd64$' "$STUB_CURL_LOG"
  grep -q 'kinfctl-9.9.9-linux-amd64.sha256$' "$STUB_CURL_LOG"
}

@test "kinfctl_install dies and leaves no binary when the downloaded .sha256 disagrees" {
  export STUB_UNAME_S=Linux STUB_UNAME_M=x86_64 STUB_SHA256=$GOOD_SHA \
    STUB_CURL_SHA256_BODY="$BAD_SHA  kinfctl-9.9.9-linux-amd64" STUB_CURL_BINARY_BODY=fake-binary
  stubbed "kinfctl_install '$WORK/bin'"
  [ "$status" -eq 1 ]
  assert_output_has "checksum"
  [ ! -e "$WORK/bin/kinfctl" ]
}

@test "kinfctl_install dies and leaves no binary when the pinned sha256 disagrees" {
  export STUB_UNAME_S=Linux STUB_UNAME_M=x86_64 STUB_SHA256=$BAD_SHA \
    STUB_CURL_SHA256_BODY="$BAD_SHA  kinfctl-9.9.9-linux-amd64" STUB_CURL_BINARY_BODY=fake-binary
  stubbed "kinfctl_install '$WORK/bin'"
  [ "$status" -eq 1 ]
  assert_output_has "pins.env"
  [ ! -e "$WORK/bin/kinfctl" ]
}

@test "kinfctl_install skips the download when the installed binary matches the pin" {
  export STUB_UNAME_S=Linux STUB_UNAME_M=x86_64 STUB_SHA256=$GOOD_SHA \
    STUB_CURL_SHA256_BODY="$GOOD_SHA" STUB_CURL_BINARY_BODY=fake-binary
  mkdir -p "$WORK/bin"; echo existing > "$WORK/bin/kinfctl"; chmod +x "$WORK/bin/kinfctl"
  stubbed "kinfctl_install '$WORK/bin'"
  [ "$status" -eq 0 ]
  [ ! -s "$STUB_CURL_LOG" ]
}

@test "prereqs_check names every missing always-local tool" {
  fake_tools kubectl
  prereqs "PROVIDER=existing; LIBVIRT_HOST=; prereqs_check"
  [ "$status" -eq 1 ]
  assert_output_lacks "kubectl"
  # BASEBIN leaves out every checked tool, so all four are missing everywhere.
  local t
  for t in helm jq curl just; do
    assert_output_has "$t" || return 1
  done
}

@test "prereqs_check stops on a Helm major version other than 3 or 4" {
  fake_tools kubectl helm jq curl just
  STUB_HELM_VERSION=v5.0.0 prereqs "PROVIDER=existing; LIBVIRT_HOST=; prereqs_check"
  assert_status 1
  assert_output_has "helm version 'v5.0.0' is not supported" || return 1
  # The message claims only what was run: Helm 4 live, Helm 3 in stub tests.
  assert_output_has "use Helm 4, which the playground was run with; Helm 3 is accepted, but only the playground's stub tests have exercised it" || return 1
  STUB_HELM_VERSION=v3.15.0 prereqs "PROVIDER=existing; LIBVIRT_HOST=; prereqs_check"
  assert_status 0
}

@test "prereqs_check for existing needs only the always-local tools" {
  fake_tools kubectl helm jq curl just
  prereqs "PROVIDER=existing; LIBVIRT_HOST=; prereqs_check"
  [ "$status" -eq 0 ]
}

@test "prereqs_check for lima needs limactl" {
  fake_tools kubectl helm jq curl just
  prereqs "PROVIDER=lima; LIBVIRT_HOST=; prereqs_check"
  [ "$status" -eq 1 ]
  assert_output_has "limactl"
}

@test "prereqs_check for local libvirt names the missing libvirt tools" {
  fake_tools kubectl helm jq curl just virsh
  prereqs "PROVIDER=libvirt; LIBVIRT_HOST=; prereqs_check"
  [ "$status" -eq 1 ]
  assert_output_has "virt-install"
  assert_output_has "qemu-img"
  assert_output_has "cloud-localds"
}

@test "remote libvirt passes with no local virsh when the host has everything" {
  fake_tools kubectl helm jq curl just
  ln -s "$REPO_ROOT/test/stubs/ssh" "$FAKEBIN/ssh"
  prereqs "PROVIDER=libvirt; LIBVIRT_HOST=me@kvm-box; prereqs_check"
  [ "$status" -eq 0 ]
  grep -q -e '-o BatchMode=yes -- me@kvm-box' "$STUB_SSH_LOG"
  [ "$(grep -c '^ARGS' "$STUB_SSH_LOG")" -eq 1 ]
}

@test "remote libvirt dies naming the host and every missing remote tool" {
  fake_tools kubectl helm jq curl just
  ln -s "$REPO_ROOT/test/stubs/ssh" "$FAKEBIN/ssh"
  export STUB_SSH_OUT='missing:virsh\nmissing:/dev/kvm'
  prereqs "PROVIDER=libvirt; LIBVIRT_HOST=me@kvm-box; prereqs_check"
  [ "$status" -eq 1 ]
  assert_output_has "me@kvm-box"
  assert_output_has "virsh"
  assert_output_has "/dev/kvm"
}

@test "remote libvirt needs local ssh" {
  fake_tools kubectl helm jq curl just
  prereqs "PROVIDER=libvirt; LIBVIRT_HOST=me@kvm-box; prereqs_check"
  [ "$status" -eq 1 ]
  assert_output_has "ssh"
}

@test "local libvirt dies naming a missing kvm device along with missing tools" {
  fake_tools kubectl helm jq curl just virsh virt-install qemu-img
  rm -f "$KVM_DEVICE"
  prereqs "PROVIDER=libvirt; LIBVIRT_HOST=; prereqs_check"
  [ "$status" -eq 1 ]
  assert_output_has "cloud-localds"
  assert_output_has "$KVM_DEVICE"
}

@test "local libvirt passes when all four tools and the kvm device exist" {
  fake_tools kubectl helm jq curl just virsh virt-install qemu-img cloud-localds
  prereqs "PROVIDER=libvirt; LIBVIRT_HOST=; prereqs_check"
  [ "$status" -eq 0 ]
}

@test "prereqs_check fails early on an unsupported platform, before tool checks" {
  fake_tools kubectl
  export STUB_UNAME_S=Darwin STUB_UNAME_M=x86_64
  prereqs "PROVIDER=existing; LIBVIRT_HOST=; prereqs_check"
  [ "$status" -eq 1 ]
  assert_output_has "Darwin x86_64"
  assert_output_has "no kinfctl release"
}

@test "kinfctl_install leaves no temp directory behind on failure" {
  export STUB_UNAME_S=Linux STUB_UNAME_M=x86_64 STUB_SHA256=$GOOD_SHA \
    STUB_CURL_SHA256_BODY="$BAD_SHA" STUB_CURL_BINARY_BODY=fake-binary
  stubbed "kinfctl_install '$WORK/bin'"
  [ "$status" -eq 1 ]
  [ -z "$(ls -A "$WORK/bin")" ]
}

@test "kinfctl_install leaves a caller's EXIT trap in place" {
  export STUB_UNAME_S=Linux STUB_UNAME_M=x86_64 STUB_SHA256=$GOOD_SHA \
    STUB_CURL_SHA256_BODY="$GOOD_SHA  kinfctl-9.9.9-linux-amd64" STUB_CURL_BINARY_BODY=fake-binary
  stubbed "trap 'echo caller-exit-trap-ran' EXIT; kinfctl_install '$WORK/bin'"
  [ "$status" -eq 0 ]
  assert_output_has "caller-exit-trap-ran"
}
