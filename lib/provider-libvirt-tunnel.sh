#!/usr/bin/env bash
# libvirt provider, remote host: the SSH local port-forward to the Kubernetes
# API server. Sourced by lib/provider-libvirt.sh; do not execute.
#
# A background ssh (ControlMaster) forwards 127.0.0.1:<port> here to
# <vm-ip>:6443 through LIBVIRT_HOST. The port is kept in .state/api-port.
# The control socket lives at a short per-checkout path,
# $PROVIDER_SOCKET_DIR/kpg-<12 hex>.sock (default directory /tmp; not $TMPDIR,
# which is long on macOS), because a Unix socket path is limited to about 104
# bytes and ssh first binds <path>.<16 random characters>. The path in use is
# kept in .state/api-tunnel.path.

PROVIDER_SOCKET_DIR="${PROVIDER_SOCKET_DIR:-/tmp}"
# Longest control path that leaves room for ssh's 17-character temporary suffix.
LIBVIRT_SOCKET_MAX=86

# _lv_text_sha256 <text>: print the sha256 of a string.
_lv_text_sha256() {
  local out
  if command -v sha256sum >/dev/null 2>&1; then out="$(printf '%s' "$1" | sha256sum)"
  else out="$(printf '%s' "$1" | shasum -a 256)"; fi || die "cannot compute a sha256"
  printf '%s\n' "${out%% *}"
}

# _lv_socket_path: print this checkout's control socket path; die if too long.
_lv_socket_path() {
  local hash path state
  state="$(_provider_state_dir)" || exit 1
  hash="$(_lv_text_sha256 "$state")" || exit 1
  path="$PROVIDER_SOCKET_DIR/kpg-${hash:0:12}.sock"
  [ "${#path}" -le "$LIBVIRT_SOCKET_MAX" ] ||
    die "the SSH control socket path $path is ${#path} bytes; ssh needs it to be at most $LIBVIRT_SOCKET_MAX. Set PROVIDER_SOCKET_DIR to a shorter directory"
  printf '%s\n' "$path"
}

# _libvirt_tunnel_args <socket> <port> <vm-ip>: set LIBVIRT_TUNNEL_ARGS to the
# ssh arguments of the API server port-forward through LIBVIRT_HOST.
_libvirt_tunnel_args() {
  LIBVIRT_TUNNEL_ARGS=(-f -N -M -S "$1"
    -o BatchMode=yes -o ExitOnForwardFailure=yes
    -L "127.0.0.1:$2:$3:6443" -- "$LIBVIRT_HOST")
}

# _lv_socket_clear <path>: close a control master at <path>, or remove a
# stale file there, so a new one can bind.
_lv_socket_clear() {
  if [ -S "$1" ]; then
    ssh -S "$1" -O exit -- "$LIBVIRT_HOST" 2>/dev/null || rm -f "$1"
  elif [ -e "$1" ]; then
    log "removing $1, a stale file where the SSH control socket goes"
    rm -f "$1" || die "cannot remove the stale file $1; remove it yourself"
  fi
}

# _lv_tunnel_stop: close the port-forward recorded in .state, if any.
_lv_tunnel_stop() {
  local state sock
  state="$(_provider_state_dir)" || exit 1
  [ -f "$state/api-tunnel.path" ] || return 0
  sock="$(cat "$state/api-tunnel.path")" || die "cannot read $state/api-tunnel.path"
  _lv_socket_clear "$sock"
  rm -f "$state/api-tunnel.path"
}

# _provider_port_in_use <port>: true if something on 127.0.0.1 accepts
# connections on <port>.
_provider_port_in_use() { (exec 3<>"/dev/tcp/127.0.0.1/$1") 2>/dev/null; }

# _lv_tunnel_start <vm-ip>: (re)start the port-forward and set
# LIBVIRT_API_PORT to its local port. (Not run in $(...): the background ssh
# would hold the substitution's pipe open.)
_lv_tunnel_start() {
  local state port sock
  state="$(_provider_state_dir)" || exit 1
  mkdir -p "$state" || die "cannot create $state"
  _lv_tunnel_stop
  sock="$(_lv_socket_path)" || exit 1
  _lv_socket_clear "$sock"
  if [ -f "$state/api-port" ]; then
    port="$(cat "$state/api-port")" || die "cannot read $state/api-port"
    # The kubeconfig names this port, so do not silently pick another.
    if _provider_port_in_use "$port"; then
      die "local port $port (saved in $state/api-port) is in use by another program; free it, or delete $state/api-port and run cluster-up again to pick a new port"
    fi
  else
    port="$(_provider_free_port)" || exit 1
  fi
  _libvirt_tunnel_args "$sock" "$port" "$1"
  ssh "${LIBVIRT_TUNNEL_ARGS[@]}" </dev/null >/dev/null 2>"$state/api-tunnel.log" ||
    die "cannot start the API port-forward 127.0.0.1:$port -> $1:6443 through $LIBVIRT_HOST: $(cat "$state/api-tunnel.log")"
  printf '%s\n' "$sock" > "$state/api-tunnel.path" || die "cannot write $state/api-tunnel.path"
  printf '%s\n' "$port" > "$state/api-port" || die "cannot write $state/api-port"
  LIBVIRT_API_PORT="$port"
}
