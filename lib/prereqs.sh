#!/usr/bin/env bash
# Prerequisite checks and kinfctl install. Source this (after lib/common.sh); do not execute.
#
#   platform_id               print darwin-arm64 | linux-amd64 | linux-arm64, else die
#   prereqs_check             die naming every missing tool for the configured provider
#   kinfctl_install <dir>     download, verify and install kinfctl to <dir>/kinfctl
#
# prereqs_check needs PROVIDER and LIBVIRT_HOST, so the caller runs config_load first.
# kinfctl_install reads the pins from PINS_FILE (default demos/routing-policy/pins.env).

_PREREQS_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
KINFCTL_RELEASES_URL="https://github.com/Kinference-AI/kinference-releases/releases/download"
LIBVIRT_TOOLS=(virsh virt-install qemu-img cloud-localds)
# Device checked for local libvirt (tests override it).
KVM_DEVICE="${KVM_DEVICE:-/dev/kvm}"

platform_id() {
  local os arch
  os="$(uname -s)"; arch="$(uname -m)"
  case "$os $arch" in
    "Darwin arm64") echo darwin-arm64 ;;
    "Linux x86_64") echo linux-amd64 ;;
    "Linux aarch64"|"Linux arm64") echo linux-arm64 ;;
    *) die "unsupported platform: $os $arch; no kinfctl release exists for it. Supported platforms are darwin-arm64, linux-amd64, linux-arm64" ;;
  esac
}

# _remote_libvirt_missing: run one ssh to LIBVIRT_HOST and print the missing items.
_remote_libvirt_missing() {
  local script out
  script="for t in ${LIBVIRT_TOOLS[*]}; do command -v \"\$t\" >/dev/null 2>&1 || echo \"missing:\$t\"; done
[ -e /dev/kvm ] || echo \"missing:/dev/kvm\""
  out="$(printf '%s\n' "$script" | ssh -o BatchMode=yes -- "$LIBVIRT_HOST" bash -s)" ||
    die "cannot run commands on LIBVIRT_HOST '$LIBVIRT_HOST' over ssh (BatchMode, so key-based login is required)"
  printf '%s\n' "$out" | sed -n 's/^missing://p'
}

prereqs_check() {
  local local_tools=(kubectl helm jq curl just) t missing=()
  platform_id >/dev/null
  [ -n "${PROVIDER:-}" ] || die "prereqs_check: PROVIDER is not set; call config_load first"
  case "$PROVIDER" in
    lima) local_tools+=(limactl) ;;
    libvirt)
      if [ -n "${LIBVIRT_HOST-}" ]; then local_tools+=(ssh); else local_tools+=("${LIBVIRT_TOOLS[@]}"); fi ;;
    existing) ;;
    *) die "prereqs_check: PROVIDER='$PROVIDER' is not valid; use one of: lima, libvirt, existing" ;;
  esac
  for t in "${local_tools[@]}"; do
    command -v "$t" >/dev/null 2>&1 || missing+=("$t")
  done
  if [ "$PROVIDER" = libvirt ] && [ -z "${LIBVIRT_HOST-}" ] && [ ! -e "$KVM_DEVICE" ]; then
    missing+=("$KVM_DEVICE")
  fi
  if [ "${#missing[@]}" -gt 0 ]; then
    die "missing required tool(s): ${missing[*]}"
  fi
  helm_major >/dev/null
  if [ "$PROVIDER" = libvirt ] && [ -n "${LIBVIRT_HOST-}" ]; then
    missing_remote="$(_remote_libvirt_missing | tr '\n' ' ')"
    if [ -n "${missing_remote// /}" ]; then
      die "missing on LIBVIRT_HOST $LIBVIRT_HOST: ${missing_remote% }"
    fi
  fi
}

_sha256_of() {
  if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | awk '{print $1}'
  else shasum -a 256 "$1" | awk '{print $1}'; fi
}

kinfctl_install() {
  local dest="${1:-}" pins platform var want url asset tmp got listed
  [ -n "$dest" ] || die "kinfctl_install: destination directory argument is required"
  pins="${PINS_FILE:-$_PREREQS_ROOT/demos/routing-policy/pins.env}"
  [ -f "$pins" ] || die "pins file not found: $pins"
  # shellcheck disable=SC1090
  source "$pins"
  platform="$(platform_id)"
  var="KINFCTL_SHA256_$(printf '%s' "$platform" | tr 'a-z-' 'A-Z_')"
  want="${!var:-}"
  [ -n "$want" ] || die "pins.env has no $var for platform $platform"

  if [ -f "$dest/kinfctl" ] && [ "$(_sha256_of "$dest/kinfctl")" = "$want" ]; then
    log "kinfctl $KINFCTL_VERSION already installed at $dest/kinfctl"
    return 0
  fi

  asset="kinfctl-$KINFCTL_VERSION-$platform"
  url="$KINFCTL_RELEASES_URL/v$KINFCTL_VERSION/$asset"
  mkdir -p "$dest"
  tmp="$(mktemp -d "$dest/.kinfctl.XXXXXX")"
  # The download runs in a subshell so its cleanup trap never replaces a
  # caller's traps; die in it exits only the subshell. The path is expanded
  # now: the function's locals are gone when the trap runs.
  (
    trap "rm -rf $(printf '%q' "$tmp")" EXIT
    trap 'exit 130' INT TERM
    curl -fsSL --retry 3 -o "$tmp/$asset" "$url" || die "download failed: $url"
    curl -fsSL --retry 3 -o "$tmp/$asset.sha256" "$url.sha256" || die "download failed: $url.sha256"
    got="$(_sha256_of "$tmp/$asset")"
    listed="$(awk '{print $1; exit}' "$tmp/$asset.sha256")"
    if [ "$got" != "$listed" ]; then
      die "kinfctl checksum mismatch: downloaded file is $got but the release's $asset.sha256 says $listed"
    fi
    if [ "$got" != "$want" ]; then
      die "kinfctl checksum mismatch: downloaded file is $got but pins.env pins $want for $platform"
    fi
    chmod +x "$tmp/$asset"
    mv "$tmp/$asset" "$dest/kinfctl"
  ) || exit 1
  log "installed kinfctl $KINFCTL_VERSION to $dest/kinfctl"
}
