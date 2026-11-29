---
title: 'Routing policy: overview'
description: What the routing-policy demo shows, what you need to run it, and where to start.
---

:::caution[This is a teaching demo]
It takes deliberate shortcuts to keep the mechanics legible, and the model servers are
simulated, so no timing here is a performance figure. Don't run this configuration in a
real environment. [Production notes](/demos/routing-policy/production-notes/) lists each
shortcut and what a real deployment does instead.
:::

:::note[Made with Claude Code]
This demo and its documentation were built with [Claude Code](https://claude.com/claude-code), Anthropic's agentic coding tool.
:::

Kinference is an inference control plane for Kubernetes and vLLM. A platform owner writes
an `InferencePolicy` that says how requests are handled: which tenant's requests may go
where, which model servers to skip when they are busy, and what to do when nothing is
left. This demo gives you one working policy to read, edit, check and exercise.

## What you'll see

You run one policy, the example policy (`policies/example-policy.yaml`), on a cluster
with two simulated copies of a model and a stand-in for an external model provider:

- Requests from the `research` tenant stay on the local copies. The provider stand-in is
  never considered.
- A copy with more than two queued prompts is skipped.
- When no copy is left, the request is refused with HTTP 403 rather than sent elsewhere.

Before the policy goes in, `kinfctl`, Kinference's own policy checker, checks it. Then
three scenarios send test load and print, for each request, where it went and which part
of the policy explains it.

## What you need

- **A cluster.** One of:
  - `lima`: a VM on a macOS arm64 laptop.
  - `libvirt`: a VM on Linux, or on a remote libvirt host over SSH.
  - `existing`: a cluster you already have, dedicated to this demo and disposable.
- **Tools:** `just`, `kubectl`, `helm` 4, `jq` and `curl`. The `prereqs` command checks
  them and downloads `kinfctl`. `kinfctl` releases exist for darwin-arm64, linux-amd64
  and linux-arm64 only, so Intel Macs aren't supported.
- **Room for the VM** (lima and libvirt): 2 CPUs, 4 GiB of memory and a 20 GiB disk free
  on the machine that runs it.

## Where to go next

1. [Concepts](/demos/routing-policy/concepts/): how the example policy decides where a request
   goes, stage by stage.
2. [Walkthrough](/demos/routing-policy/walkthrough/): every command, from creating the
   cluster to cleaning up, with sample reports.
3. [Reference](/demos/routing-policy/reference/): the commands, the settings and the
   pinned versions, on one page.
