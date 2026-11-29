---
title: 'Routing policy: concepts'
description: How a Kinference routing policy decides where a request goes, shown with the demo's example policy.
---

In this demo, requests reach the model servers through a gateway, and Kinference decides
which model server serves each one. An `InferencePolicy` holds that decision: its rules
match requests, and a matched rule's route works through a fixed set of stages until one
model server is left, or none is.

## The example policy

This is the whole file, `policies/example-policy.yaml`. Its routing rules are under
`spec.rules`, which `just demo routing-policy listing` prints on their own.

<!-- example-policy -->

## The rule, stage by stage

The policy has one rule, `sensitive-workloads-stay-local`. A request that matches it goes
through these stages in order:

1. `matches`: the rule applies to requests whose `x-tenant` header is `research`. The
   client sets that header, so it is not authentication. A request no rule matches is
   served locally too (`unmatched: ServeLocal`).
2. `consider`: the candidates are the local model servers that serve the model the
   request asks for (`fromRequest: true`). The provider stand-in is not local, so this
   rule never considers it.
3. `exclude`: `avoid-busy-replicas` drops any local copy with more than two queued
   prompts.
4. `select`: of the copies left, the one with the lowest predicted time to first
   token (`PredictedTTFT`) serves the request.
5. `onEmpty`: if no copy is left, `Reject` refuses the request with HTTP 403, naming
   the rule, rather than sending it elsewhere.

## What runs in the cluster

- **Two model copies,** `copy-a` and `copy-b`. Both are `llm-d-inference-sim`, a
  simulator that echoes prompts and needs no GPU. Every latency, queue length and cache
  signal comes from the simulator.
- **A provider stand-in,** in its own namespace. It is also a simulator, standing in for
  an external model provider. The example policy never sends a research request there, and the
  scenarios check that it receives nothing.
- **Kinference and its gateway.** The scenarios reach the gateway through a port-forward.

## What each scenario shows

Each scenario prints a report: one line per step with where the request went, then a
summary. Timings in the reports are simulated.

- **busy-copies:** the `avoid-busy-replicas` exclusion, step by step. Both copies idle,
  then one busy, then both busy, when the request is refused and the provider stand-in
  receives nothing. Then the load is removed. All four steps are required checks.
- **cache-vs-load:** whether a cached prompt prefix moves Kinference's choice, and that
  the busy rule still excludes a warm copy. The busy rule is the one required check; the
  cache result is a finding, reported and never scored.
- **broken-policy:** `kinfctl` checks two deliberately wrong policies and must flag each
  one. It prints `kinfctl`'s diagnostics as written.
