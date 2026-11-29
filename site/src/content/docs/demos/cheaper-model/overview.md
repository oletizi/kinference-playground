---
title: 'A smaller model for small requests: overview'
prev: 'Batch work where there is room: walkthrough'
description: What the cheaper-model demo shows, what it does not, what you need to run it, and where to start.
---

:::caution[This is a teaching demo]
It takes deliberate shortcuts to keep the mechanics legible, and the model servers are
simulated, so no timing here is a performance figure. The latency budget is a configured
bound on simulated predictions: the budget scenario is a functional test, not a benchmark.
Don't run this configuration in a real environment. It adds no shortcuts beyond the ones
every demo shares, which the routing-policy demo's
[production notes](/demos/routing-policy/production-notes/) list.
:::

:::note[Made with Claude Code]
This demo and its documentation were built with [Claude Code](https://claude.com/claude-code), Anthropic's agentic coding tool.
:::

Kinference is an inference control plane for Kubernetes and vLLM. A platform team that
serves a standard model may want some requests answered by a smaller model instead: small
requests always, and others when the smaller model can still respond in time. This demo
shows two Kinference policies for that, with one scenario each.

## What you'll see

The demo adds one simulated model server, `small-a`, serving `sim-model-small`, next to the
two standard copies, `copy-a` and `copy-b`. Every request asks for the standard model.

- **By size.** A request with a prompt under 100 input tokens and `max_tokens` under 50 is
  served by the small model. Any other request keeps the standard model. Six requests on
  either side of the two bounds show it.
- **By latency budget.** The policy considers both models, drops any candidate whose
  predicted time to first token is over 404 ms, and serves the lowest prediction left.
  When nothing is left, the request is refused with HTTP 403. Three requests, with
  different workers kept busy, show the small model served, a refusal, and a standard copy
  served.

:::caution[The budget scenario is held back]
It is not yet a reliable check. Its refusal step must
show that no model server received the refused request, and it reads each server's log
to do that. Those logs rotate. The refusal step is step 2: in 4 of 7 recorded runs on a
kind cluster, step 2 was inconclusive because a worker's log rotated inside the step, and
the scenario exited 1. The decisions and predictions are still shown. The size scenario is not affected. The
[walkthrough](/demos/cheaper-model/walkthrough/#6-run-the-budget-scenario) has the
details.
:::

## What it does not show

- **That the small model costs less.** "Less expensive" is an illustrative assumption. Two
  simulator model names, one called small, establish neither real cost nor equal answer
  quality.
- **That a small request is a simple one.** Request size is the chosen rule. It stands in
  for "simple prompts" and is not evidence that a prompt suits the small model.
- **A choice by cost.** The budget policy picks by predicted speed, and each step had at
  most one candidate within the budget. Choosing between two candidates within the budget
  is not demonstrated.
- **A comparison of the models.** All three servers run the same simulator settings, and
  in a recorded run the small model's predictions left its prompt out. The 404 ms budget
  is tuned to this stack and must be worked out again if the prompts, the simulator
  settings or the versions change.

## What you need

- **The playground cluster.** If you set one up for another demo, this demo uses it.
  Otherwise, the routing-policy overview's
  [What you need](/demos/routing-policy/overview/#what-you-need) lists the cluster
  options, the tools and the room a VM takes.
- **Room for one more simulator.** `additions-install` adds `small-a`, and
  `additions-remove` takes it away again.
- **One policy at a time.** Each scenario needs its own policy applied first, and applying
  one replaces whichever policy the pool had.

## Where to go next

1. [Walkthrough](/demos/cheaper-model/walkthrough/): every command, from setting up the
   cluster to cleaning up, with a sample report.
2. [Limits](/demos/cheaper-model/walkthrough/#8-limits): the full list of what the two
   scenarios leave out.
