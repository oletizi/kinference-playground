---
title: 'Simple prompts to a less expensive model: overview'
prev: 'Batch work where there is room: walkthrough'
description: What the cheaper-model demo shows, what it does not, what you need to run it, and where to start.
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

Kinference is an inference control plane for Kubernetes and vLLM. Buoyant's example on
[kinference.ai](https://kinference.ai/), "Send the simple prompts to less expensive
models", is a policy rule that matches simple prompts asking for an expensive model,
considers a less expensive model next to it, and lets Kinference pick the copy with the
lowest predicted time to first token. This demo runs a policy of that shape.

## What you'll see

The demo adds one simulated model server, `small-a`, serving `sim-model-small`, next to the
two standard copies, `copy-a` and `copy-b`, serving `sim-model`. Every request asks for
`sim-model`. `small-a` uses its own routing profile, configured so that Kinference
predicts it answers its first token sooner.

Three requests show it:

1. A short request from tenant `cheap-app` matches the rule and is served by the cheaper
   model.
2. A five-turn `cheap-app` conversation matches the rule and is served by the cheaper
   model too.
3. The same kind of conversation from another tenant matches no rule and keeps the model
   it asked for.

Next to each request the report shows every candidate's predicted time to first token,
as Kinference recorded it.

## What it does not show

- **That the cheaper model costs less or answers as well.** "Cheaper" and "less
  expensive" are illustrative labels: two simulator model names and two routing profiles
  establish neither real cost nor answer quality.
- **Which prompts are simple.** Buoyant's example matches prompts by complexity. This
  demo matches a tenant in its place. The tenant match stands in for identifying a simple
  prompt.
- **Real timings.** The profiles' numbers are configured, simulated values, not
  performance figures.

## What you need

- **The playground cluster.** If you set one up for another demo, this demo uses it.
  Otherwise, the routing-policy overview's
  [What you need](/demos/routing-policy/overview/#what-you-need) lists the cluster
  options, the tools and the room a VM takes.
- **Room for one more simulator.** `additions-install` adds `small-a`, and
  `additions-remove` takes it away again.
- **The cheaper-model policy applied.** Applying it replaces whichever policy the pool had.

## Where to go next

1. [Walkthrough](/demos/cheaper-model/walkthrough/): every command, from setting up the
   cluster to cleaning up, with a sample report.
2. [Limits](/demos/cheaper-model/walkthrough/#7-limits): the full list of what the
   scenario leaves out.
