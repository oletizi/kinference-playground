---
title: 'Burst to a provider: overview'
prev: 'Routing policy: production notes'
description: What the provider-burst demo shows, what you need to run it, and where to start.
---

:::caution[This is a teaching demo]
It takes deliberate shortcuts to keep the mechanics legible, and the model servers are
simulated, so no timing here is a performance figure. The provider is a stand-in on the
cluster, not an outside service. Don't run this configuration in a real environment.
[Production notes](/demos/provider-burst/production-notes/) lists what this demo adds to
the shortcuts every demo shares, and what a real deployment does instead.
:::

:::note[Made with Claude Code]
This demo and its documentation were built with [Claude Code](https://claude.com/claude-code), Anthropic's agentic coding tool.
:::

Kinference is an inference control plane for Kubernetes and vLLM. Many platform teams run
their own model servers and also pay for an outside model provider. They want requests
served on their own copies first, and sent to the provider only when every local copy is
saturated: burst to cloud. Some tenants must never leave the cluster, whatever the load.
For those tenants a full cluster should mean a refused request, not a quiet trip to the
provider: fail closed. This demo gives you one policy that does both.

## What you'll see

You run one policy, `policies/provider-burst.yaml`, on the playground cluster: two
simulated copies of a model (`copy-a` and `copy-b`) and a provider stand-in, a third
simulator that plays the outside provider. The policy has one rule for two tenants:

- While a local copy has room, a `burst-app` request is served on that copy.
- A copy with more than two queued prompts is skipped. When both are skipped, a
  `burst-app` request goes to the provider stand-in.
- A `burst-restricted` request never goes to the provider stand-in. When both copies are
  skipped, it is refused with HTTP 403, and the stand-in receives nothing.

Before the policy goes in, `kinfctl`, Kinference's own policy checker, checks it. Then one
scenario sends three requests, one for each case above, and prints where each went and
which part of the policy explains it.

Where a served request went is read from its response's `x-inference-pod` header. When
the provider stand-in serves a request, the simulator sets that header itself; Kinference
does not add it. An external provider would not send one, so with a real provider you
would need its own logs, or another per-request record, to see where a request went.
[Production notes](/demos/provider-burst/production-notes/#the-destination-header-comes-from-the-stand-in)
covers this.

## What you need

- **The playground cluster.** If you set one up for another demo, this demo uses it as it
  is and adds nothing to it. Otherwise, the routing-policy overview's
  [What you need](/demos/routing-policy/overview/#what-you-need) lists the cluster
  options, the tools and the room a VM takes.
- **One policy at a time.** Applying this demo's policy replaces whichever policy the pool
  had, for example the routing-policy demo's example policy. The walkthrough shows how to
  switch back.

## Where to go next

1. [Walkthrough](/demos/provider-burst/walkthrough/): every command, from setting up the
   cluster to cleaning up, with a sample report.
2. [How to read the report](/demos/provider-burst/walkthrough/#6-how-to-read-the-report):
   where each request went, and how the scenario shows the stand-in received nothing.
3. [Production notes](/demos/provider-burst/production-notes/): what a real provider adds
   that the stand-in leaves out.
