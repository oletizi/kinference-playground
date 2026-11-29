---
title: 'Batch work where there is room: overview'
prev: 'Model aliases: walkthrough'
description: What the batch-headroom demo shows, what you need to run it, and where to start.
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

Kinference is an inference control plane for Kubernetes and vLLM. Platform teams often run
batch jobs and interactive traffic on the same model servers. They want batch work to use
only a copy with room to spare, and to be turned away when no copy has room, rather than
pile onto copies that are already loaded. Interactive requests should still be served.
This demo gives you one policy that says that.

## What you'll see

You run one policy, `policies/batch-headroom.yaml`, on the playground cluster's two
simulated model copies, `copy-a` and `copy-b`. A request's tenant says what kind of work it
is: `batch-jobs` for batch work, `batch-interactive` for interactive work.

- A copy with more than two queued prompts has no room for batch work (the queue is the
  only reading the policy uses), so a `batch-jobs` request goes to the copy that still
  has room.
- When neither copy has room, a `batch-jobs` request is refused with HTTP 403, and neither
  copy receives it.
- A `batch-interactive` request is served by a local copy even then. That shows only that
  it was served, not how long it waited: it queues behind the same load.

Before the policy goes in, `kinfctl`, Kinference's own policy checker, checks it. Then one
scenario keeps the copies loaded, sends three requests, one for each case above, and
prints where each went and which part of the policy explains it.

## What you need

- **The playground cluster.** If you set one up for another demo, this demo uses it as it
  is and adds nothing to it. Otherwise, the routing-policy overview's
  [What you need](/demos/routing-policy/overview/#what-you-need) lists the cluster
  options, the tools and the room a VM takes.
- **One policy at a time.** Applying this demo's policy replaces whichever policy the pool
  had. The walkthrough shows how to switch back.

## Where to go next

1. [Walkthrough](/demos/batch-headroom/walkthrough/): every command, from setting up the
   cluster to cleaning up, with a sample report.
2. [How to read the report](/demos/batch-headroom/walkthrough/#6-how-to-read-the-report):
   how the scenario shows neither copy received the refused request.
3. [Limits](/demos/batch-headroom/walkthrough/#7-limits): what "room to spare" measures,
   and what the scenario leaves out.
