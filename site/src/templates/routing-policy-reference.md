---
title: Reference
description: The routing-policy demo's commands, its settings and the versions it pins.
---

## Commands

Run each command from the repository root as `just demo routing-policy <command>`. They
are listed in the order a run uses them.

| Command | What it does |
| --- | --- |
| `config` | Creates `config.local.env` from the example if it's absent, then prints the effective config. |
| `prereqs` | Checks the tools for your provider and installs `kinfctl` to `.state/bin`. |
| `cluster-up` | Creates (or reuses) the cluster for your provider. For a VM, the kubeconfig goes in `.state/kubeconfig`. |
| `install` | Installs Gateway API, the gateway, Kinference, the simulators and the provider stand-in, and waits until they're ready. |
| `policy-check` | Checks a policy file with `kinfctl`, alone and then against the installed pool, and prints `kinfctl`'s own output. Defaults to `policies/listing-1.yaml`. |
| `policy-apply` | Checks a policy file against the pool, applies it, attaches it to the pool and waits until it's in effect. Defaults to `policies/listing-1.yaml`. |
| `status` | Shows the provider and context, what the playground installed, readiness, and the policy in effect. Changes nothing. |
| `run` | Runs one scenario (`busy-copies`, `cache-vs-load` or `broken-policy`) and prints its report. |
| `listing` | Prints a policy file's `spec.rules`, the part of the file Listing 1 shows. Defaults to `policies/listing-1.yaml`. |
| `uninstall` | Deletes everything `install` and `policy-apply` recorded, and nothing else. |
| `cluster-down` | Deletes the playground VM. With `existing`, it deletes nothing. |

Policy file arguments are relative to `demos/routing-policy/`, for example
`policies/my-policy.yaml`.

## Settings

Settings live in `demos/routing-policy/config.local.env`, which `config` creates and git
ignores. That file is the only source of values: environment variables with the same
names are ignored.

| Setting | Example value | What it is |
| --- | --- | --- |
| `PROVIDER` | `lima` | Where the cluster comes from: `lima`, `libvirt` or `existing`. |
| `KUBE_CONTEXT` | `CHANGE_ME` | `existing` only: the kubectl context of the dedicated cluster. Leave it as it is with `lima` or `libvirt`. |
| `VM_NAME` | `kinference-playground` | `lima` and `libvirt`: the VM's name, a hostname label (lowercase letters, digits and `-`). |
| `VM_CPUS` | `2` | The VM's CPUs. |
| `VM_MEMORY` | `4GiB` | The VM's memory, written `<n>GiB`. |
| `VM_DISK` | `20GiB` | The VM's disk, written `<n>GiB`. |
| `LIBVIRT_HOST` | (empty) | `libvirt` only: `user@host` for a remote libvirt host, or empty for this machine. |
| `GATEWAY_LOCAL_PORT` | `8080` | The local port the scenarios forward the gateway to. |
| `NAMESPACE` | `kinference-playground` | The namespace the demo installs into, up to 54 characters. The provider stand-in goes in `<NAMESPACE>-provider`. Neither may exist before the first `install`. |

The VM sizes are for the simulated model servers, which need no GPU. The machine that
runs the VM needs that much free memory and disk on top of its own use. Sizes below these
were not tested.

## Pinned versions

The playground was verified with these versions, pinned in `demos/routing-policy/pins.env`.
A different version may behave differently. The file's sha256 checksums are left out here.

<!-- pins -->
