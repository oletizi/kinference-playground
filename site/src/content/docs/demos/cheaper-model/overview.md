---
title: 'A smaller model for small requests: overview'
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

Kinference is an inference control plane for Kubernetes and vLLM. A platform team that
serves a standard model may want small requests answered by a smaller model instead. This
demo shows a Kinference policy for that: a request goes to the smaller model when it fits
within that model's limits, and any other request keeps the model it asked for.

## What you'll see

The demo adds one simulated model server, `small-a`, serving `sim-model-small`, next to the
two standard copies, `copy-a` and `copy-b`. Every request asks for the standard model.

A request with a prompt under 100 input tokens and `max_tokens` under 50 is served by the
small model. Any other request keeps the standard model. Six requests, on either side of
the two bounds, show it.

## What it does not show

- **That the small model costs less.** "Less expensive" is an illustrative assumption. Two
  simulator model names, one called small, establish neither real cost nor equal answer
  quality.
- **That a small request is a simple one.** Request size is the chosen rule. It stands in
  for "simple prompts" and is not evidence that a prompt suits the small model.
- **The exact input bound.** The input bound is tested with a margin of about 15 tokens
  either side of 100, not at 99 and 100.

## What you need

- **The playground cluster.** If you set one up for another demo, this demo uses it.
  Otherwise, the routing-policy overview's
  [What you need](/demos/routing-policy/overview/#what-you-need) lists the cluster
  options, the tools and the room a VM takes.
- **Room for one more simulator.** `additions-install` adds `small-a`, and
  `additions-remove` takes it away again.
- **The size policy applied.** Applying it replaces whichever policy the pool had.

## Where to go next

1. [Walkthrough](/demos/cheaper-model/walkthrough/): every command, from setting up the
   cluster to cleaning up, with a sample report.
2. [Limits](/demos/cheaper-model/walkthrough/#7-limits): the full list of what the
   scenario leaves out.
