---
title: 'Model aliases: overview'
prev: 'Burst to a provider: production notes'
description: What the model-aliases demo shows, what you need to run it, and where to start.
---

:::caution[This is a teaching demo]
It takes deliberate shortcuts to keep the mechanics legible, and the model servers are
simulated, so no timing here is a performance figure. Don't run this configuration in a
real environment. It adds no shortcuts beyond the ones every demo shares, which the
routing-policy demo's [production notes](/demos/routing-policy/production-notes/) list.
:::

:::note[Made with Claude Code]
This demo and its documentation were built with [Claude Code](https://claude.com/claude-code), Anthropic's agentic coding tool.
:::

Kinference is an inference control plane for Kubernetes and vLLM. A platform team often
wants clients to ask for a stable name, such as `chat`, while the model behind that name
changes. Kinference supports this with aliases: a worker set declares the model it serves
and, next to it, other names it answers to. This demo shows how a request by name finds
its worker set when no policy is attached.

## What you'll see

The demo adds two simulated model servers to the playground cluster, each in its own
worker set:

- `alias-x` serves `sim-alias-x` and also answers to `chat` and `chat-shared`.
- `alias-y` serves `sim-alias-y` and also answers to `chat-shared`.

One scenario sends four requests, each asking for a different name:

- `chat`, declared only by `alias-x`, is served by `alias-x`.
- `sim-alias-x`, the model's own name, is served by `alias-x`: an alias does not hide it.
- `chat-shared`, declared by both, is served by either. One request says nothing about
  how such requests split between them.
- `no-such-model`, declared by neither, gets Kinference's HTTP 503.

The report also notes what the response's `model` field names. On the pinned versions it
named the worker set's own model (`sim-alias-x` for `chat`), not the alias the client
sent.

## What you need

- **The playground cluster.** If you set one up for another demo, this demo uses it.
  Otherwise, the routing-policy overview's
  [What you need](/demos/routing-policy/overview/#what-you-need) lists the cluster
  options, the tools and the room a VM takes.
- **No policy attached.** Aliases are shown with basic model routing, so the scenario
  refuses to run while the pool has a policy. The walkthrough's `policy-detach` command
  removes it and records what it removed.
- **Room for two more simulators.** `additions-install` adds them, and `additions-remove`
  takes them away again.

## Where to go next

1. [Walkthrough](/demos/model-aliases/walkthrough/): every command, from setting up the
   cluster to cleaning up, with a sample report.
2. [How to read the report](/demos/model-aliases/walkthrough/#4-how-to-read-the-report):
   what the 503 says, and why the shared alias's result is not load spreading.
