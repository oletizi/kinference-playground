#!/usr/bin/env bash
# Reader configuration. Source this (after lib/common.sh); do not execute.
#
#   config_load <demo-dir>   source <demo-dir>/config.local.env and validate it
#   config_print             print every known key as KEY=value, fixed order

# Every key the config knows, in print order.
CONFIG_KEYS=(PROVIDER KUBE_CONTEXT VM_NAME VM_CPUS VM_MEMORY VM_DISK
  LIBVIRT_HOST GATEWAY_LOCAL_PORT NAMESPACE)

_CONFIG_LOADED=0

# _config_require <key> [allow-empty]: die unless the key is set, not CHANGE_ME
# and (unless allow-empty is "allow-empty") not empty.
_config_require() {
  local key="$1" mode="${2:-}" value
  if [ -z "${!key+x}" ]; then
    die "config.local.env: required key $key is not defined"
  fi
  value="${!key}"
  if [ "$value" = "CHANGE_ME" ]; then
    die "config.local.env: $key is still CHANGE_ME; set it to a value for your environment"
  fi
  if [ -z "$value" ] && [ "$mode" != "allow-empty" ]; then
    die "config.local.env: required key $key is empty"
  fi
}

# _config_demo_name: print the demo the recipe runs in (every recipe runs in
# demos/<name>/), or <demo> when the working directory is not a demo's.
_config_demo_name() {
  if [ "$(basename "$(dirname "$PWD")")" = demos ]; then basename "$PWD"; else printf '<demo>\n'; fi
}

config_load() {
  local dir="${1:-}" file key
  [ -n "$dir" ] || die "config_load: demo directory argument is required"
  file="$dir/config.local.env"
  [ -f "$file" ] || die "config.local.env not found in $dir; run 'just demo $(_config_demo_name) config' from the playground root to create it from base/config.example.env"

  # Ignore stale values from the caller's environment.
  for key in "${CONFIG_KEYS[@]}"; do unset "$key"; done
  # shellcheck disable=SC1090
  source "$file"

  _config_require PROVIDER
  local required
  case "$PROVIDER" in
    lima|libvirt) required=(VM_NAME VM_CPUS VM_MEMORY VM_DISK GATEWAY_LOCAL_PORT NAMESPACE) ;;
    existing) required=(KUBE_CONTEXT GATEWAY_LOCAL_PORT NAMESPACE) ;;
    *) die "config.local.env: PROVIDER='$PROVIDER' is not valid; use one of: lima, libvirt, existing" ;;
  esac
  for key in "${required[@]}"; do _config_require "$key"; done
  # LIBVIRT_HOST must be defined for libvirt; empty means the local machine.
  if [ "$PROVIDER" = libvirt ]; then _config_require LIBVIRT_HOST allow-empty; fi

  if [ -n "${VM_CPUS+x}" ] && [ "$PROVIDER" != existing ]; then
    [[ "$VM_CPUS" =~ ^[1-9][0-9]*$ ]] || die "config.local.env: VM_CPUS='$VM_CPUS' must be a positive integer"
  fi
  if [ "$PROVIDER" != existing ]; then
    # VM_NAME becomes a hostname, a Lima instance name and libvirt domain and
    # volume names, so it must be a hostname label.
    [[ "$VM_NAME" =~ ^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$ ]] ||
      die "config.local.env: VM_NAME='$VM_NAME' must be a hostname label: lowercase letters, digits and '-', 1 to 63 characters, starting and ending with a letter or digit"
    for key in VM_MEMORY VM_DISK; do
      [[ "${!key}" =~ ^[1-9][0-9]*GiB$ ]] || die "config.local.env: $key='${!key}' must look like 8GiB (a positive whole number followed by GiB)"
    done
  fi
  if ! [[ "$GATEWAY_LOCAL_PORT" =~ ^[1-9][0-9]{0,4}$ ]] || [ "$GATEWAY_LOCAL_PORT" -gt 65535 ]; then
    die "config.local.env: GATEWAY_LOCAL_PORT='$GATEWAY_LOCAL_PORT' must be an integer from 1 to 65535"
  fi
  # NAMESPACE and NAMESPACE-provider (the provider stand-in's namespace, 9
  # characters longer) must both be DNS labels of at most 63 characters.
  if ! [[ "$NAMESPACE" =~ ^[a-z0-9]([-a-z0-9]*[a-z0-9])?$ ]] || [ "${#NAMESPACE}" -gt 54 ]; then
    die "config.local.env: NAMESPACE='$NAMESPACE' must be lowercase letters, digits and '-', start and end with a letter or digit, and be at most 54 characters (the provider stand-in uses $NAMESPACE-provider)"
  fi

  # Make unset optional keys explicit so later code can read them under set -u.
  for key in "${CONFIG_KEYS[@]}"; do
    printf -v "$key" '%s' "${!key-}"
  done
  _CONFIG_LOADED=1
}

config_print() {
  local key
  [ "$_CONFIG_LOADED" = 1 ] || die "config_print: call config_load first"
  for key in "${CONFIG_KEYS[@]}"; do
    printf '%s=%s\n' "$key" "${!key}"
  done
}
