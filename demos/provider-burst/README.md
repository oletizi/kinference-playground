# Burst to a provider with Kinference

> **This is a teaching demo, not a deployment blueprint.** It takes deliberate shortcuts
> to keep the mechanics legible, and the model servers are simulated. Do not run this
> configuration in a real environment. The shortcuts the playground shares are listed in
> the routing-policy demo's [PRODUCTION-NOTES.md](../routing-policy/PRODUCTION-NOTES.md).
> This demo adds one more, a provider stand-in reached over plain HTTP; its own
> [PRODUCTION-NOTES.md](PRODUCTION-NOTES.md) covers it.
>
> **Timings are simulated.** The model servers are simulators (llm-d-inference-sim), so
> nothing here is a performance figure.

Kinference is an inference control plane for Kubernetes and vLLM. Many platform teams
run their own model servers and also pay for an outside model provider. They want
requests served on their own copies first, and sent to the provider only when every
local copy is saturated: burst to cloud. Some tenants must never leave the cluster,
whatever the load. For those tenants a full cluster should mean a refused request, not
a quiet trip to the provider: fail closed.

One Kinference policy can do both. This demo gives you that policy and one scenario that
shows each part:

- the policy, [`policies/provider-burst.yaml`](policies/provider-burst.yaml);
- `kinfctl`, Kinference's own policy checker, run before the policy is applied;
- the `provider-burst` scenario, which sends three requests and prints where each one
  went and why.

It runs on the same playground cluster as the other demos: two simulated local copies
(`copy-a` and `copy-b`) and a provider stand-in (a third simulator that plays the outside
provider). It adds nothing to that cluster.

All commands below run from the repository root with `just demo provider-burst <target>`.
To list the targets: `just demo provider-burst default`. Policy file arguments are
relative to `demos/provider-burst/`.

## Pinned versions

The demo uses the playground's pins in [`base/pins.env`](../../base/pins.env): Kinference
0.1.0-alpha.8 (charts, image and `kinfctl`) and llm-d-inference-sim v1.2.0, pinned by
digest. The routing-policy README's [pinned versions](../routing-policy/README.md#pinned-versions)
table lists the rest. A different version may behave differently.

## 1. Set up the cluster

If you already have a playground cluster from another demo, skip to section 2: this
demo uses the same install.

Otherwise, the steps are the same for every demo. The routing-policy README explains
each one in detail, including which `PROVIDER` to choose
([prerequisites](../routing-policy/README.md#1-prerequisites) and
[configuration](../routing-policy/README.md#2-configure)).

```bash
just demo provider-burst config        # creates config.local.env at the top from the example, then prints it
just demo provider-burst prereqs       # checks tools, installs kinfctl to .state/bin
just demo provider-burst cluster-up    # creates (or reuses) the cluster for your PROVIDER
just demo provider-burst install       # installs the gateway, Kinference, the copies and the provider stand-in
just demo provider-burst status        # what is installed, readiness, which policy is in effect
```

Some demos add their own model servers to the shared cluster. This one does not, so its
additions targets only say so:

```bash
just demo provider-burst additions-install   # prints that provider-burst has no additions
just demo provider-burst additions-remove    # prints that provider-burst has no additions
```

## 2. Read the policy

```bash
just demo provider-burst listing       # prints the policy's rules (its spec.rules)
```

The policy has one rule, `burst-to-provider`, for the tenants `burst-app` and
`burst-restricted`. The tenant is the `x-tenant` header, which the client sets; it is
not authentication. In words:

- **Consider** both kinds of destination for the requested model: the local copies and
  the provider stand-in.
- **Exclude** any local copy with more than two queued prompts (`avoid-busy-replicas`).
  For `burst-restricted` only, exclude the provider stand-in as well
  (`restricted-stays-local`).
- **Select** a local copy first, the one with the lowest predicted time to first token.
  Only when no local copy is left, select the provider stand-in.
- **If nothing is left**, reject the request (`onEmpty: Reject`).

So `burst-app` bursts to the provider when both copies are busy, and `burst-restricted`
is refused instead. Requests no rule matches are served locally
(`unmatched: ServeLocal`).

The scenario is written for this policy as shipped, and its explanations describe these
rules. It checks the policy in effect against the shipped policy's spec (a fixed hash)
and refuses to run against any other policy, an edited copy of this file included. To
experiment, copy the file, change the copy, and check it with `policy-check`. To run the
scenario again afterwards, restore the shipped policy (section 7).

## 3. Check the policy

```bash
just demo provider-burst policy-check
```

`policy-check` runs `kinfctl check` twice and prints `kinfctl`'s own output: on the
policy alone, then against the pool installed in your cluster. Exit code `0` means
`kinfctl` found nothing to fix. The routing-policy README's
[check section](../routing-policy/README.md#6-check-the-policy) explains the other codes.

## 4. Apply the policy

```bash
just demo provider-burst policy-apply
```

`policy-apply` checks the file against the pool, applies it, points the pool's
`spec.policyRef` at it and waits until Kinference has adopted it. The pool has one
policy at a time, so this replaces whichever policy was attached before, for example
the routing-policy demo's example policy. To go back to that demo, run
`just demo routing-policy policy-apply`. `status` shows which policy is in effect.

## 5. Run the scenario

```bash
just demo provider-burst run
```

The scenario port-forwards to the gateway, the simulators, the provider stand-in and
Kinference's admin port (all on `127.0.0.1`), then runs three steps. Each is a required
check.

1. **Both copies idle.** A `burst-app` request is served by a local copy.
2. **Both copies busy.** The scenario holds requests open on each copy until
   Kinference sees more than two queued prompts on both. A `burst-app` request is then
   served by the provider stand-in.
3. **Both copies still busy.** A `burst-restricted` request is refused with HTTP 403
   naming the rule, and the provider stand-in receives nothing.

A "busy" copy is one the scenario keeps busy by holding requests open on it; those
requests go straight to the copy, not through Kinference. Before each request the
scenario waits until the queue reading has settled, and it reads the queue again right
after. If the reading changed around the request, the step is inconclusive.

## 6. How to read the report

Each step prints a line such as `[pass] step 2: expected ...; got ...`.

- **Where a request went** comes only from its own response, never from an expectation
  or a counter. A served response names its pod in the `x-inference-pod` header. A
  refusal is a 403 whose body names the rule.
- **The provider's header is the stand-in's.** In step 2 the provider-served response
  carries `x-inference-pod` naming the provider stand-in's pod. The simulator stand-in
  sets that header itself: a request sent straight to it returns the same header. An
  external provider would not send one, so on a real provider you would need the
  provider's own logs, or another per-request record, to see where a request went.
- **"Nothing sent to the provider stand-in"** in step 3 rests on two things. The first
  is Kinference's refusal. The second is the stand-in's own log, checked by request ID.
  A log can only show that a request is missing if it covers the whole time around it.
  So the scenario sends one marker request straight to the stand-in before the step's
  request, and one after, and the log must hold both markers in order. If either marker
  is missing (for example because the log was rotated), the step is inconclusive. If the
  request ID is in the log, the step fails.
- `per the policy:` marks the policy's reading: why the policy should have sent the
  request there. `Kinference reported:` marks Kinference's own words, used only when it
  refused a request and named the rule. Kinference gives no reason for a 200.
- **Required checks** are `pass`, `fail` or `inconclusive`. `inconclusive` means the
  scenario could not establish that the conditions held (a queue did not settle, a
  destination could not be read, the log was not covered), so it claims nothing either
  way. A failed or inconclusive step explains itself with `the policy intended:`, not
  `per the policy:`, because that is not what happened.
- **The decision outcome line** under each step shows how Kinference's
  `kinference_policy_decisions_total` counter moved, for example
  `{outcome="chosen"} +1`, or `{outcome="rejected_on_empty"} +1` for a refusal. It counts
  all of Kinference's decisions, not this request's alone, so it is shown next to the
  step and never scored.
- The exit code is `0` only when every required check passed, and `1` otherwise. A
  scenario that stops with an `[error]` line (another policy in effect, a port taken, a
  forward that would not start) also exits 1 and prints no summary.

## Sample report

This sample is a recorded run on these pins: an acceptance run of this demo, with
`PROVIDER=existing` on a kind cluster made for it, which is why the context in its
header is `kind-pg-accept`; with `lima` or `libvirt` the context is
`kinference-playground`. It is one run; pod names, request IDs and queue readings
differ from run to run. Progress lines (starting with `[provider-burst.sh]`) are trimmed
where marked with `…`, except the lines that start a hold or send a step's request;
every other line is as the scenario printed it.

```text
== scenario provider-burst (context kind-pg-accept, namespace kinference-playground)
Kinference 0.1.0-alpha.8. The model servers are simulators: every timing here is simulated, not a measurement of real inference.
policy in effect: provider-burst (spec sha256 ff0349edf44fe826e3622b47d3f846f4132e9e7257599bae1eec4595fa26ca5f), attached=yes adopted=yes
The provider-burst policy (provider-burst, spec sha256 ff0349edf44fe826e3622b47d3f846f4132e9e7257599bae1eec4595fa26ca5f) is in effect: attached to pool inference-pool and adopted by Kinference
…
-- step 1: both copies idle
  preconditions: copy-a idle=settled, copy-b idle=settled
[provider-burst.sh] send step-1: request kpg-1795957326-6b69c8f8-step-1, HTTP 200, x-inference-pod 'copy-a-8566b7d85d-ggdkm', destination copy-a
[pass] step 1: expected a local copy (copy-a or copy-b); got copy-a (HTTP 200); per the policy: neither copy had more than 2 queued prompts, so avoid-busy-replicas dropped neither, and select takes a local copy before it considers the provider stand-in
  decision outcome (kinference_policy_decisions_total): {outcome="chosen"} +1 (a counter over all of Kinference's traffic, not a receipt for this request; shown, not scored)
-- step 2: both copies busy
[provider-burst.sh] holding 6 requests open on copy-a (sent to its Service, not through the gateway)
[provider-burst.sh] holding 6 requests open on copy-b (sent to its Service, not through the gateway)
…
[provider-burst.sh] send step-2: request kpg-1795957347-eea6911e-step-2, HTTP 200, x-inference-pod 'provider-standin-9555ccbb4-ppksk', destination provider
…
  preconditions: copy-a above 2 before=settled, copy-b above 2 before=settled, copy-a above 2 after=settled, copy-b above 2 after=settled
  destination evidence: the response's x-inference-pod header. The simulator stand-in sets this header itself (a request sent straight to it returns the same header); an external provider would not send one.
[pass] step 2: expected the provider stand-in; got provider (HTTP 200); per the policy: both copies had more than 2 queued prompts, so avoid-busy-replicas dropped both; the provider stand-in was the only candidate left, so the request burst to it
  decision outcome (kinference_policy_decisions_total): {outcome="chosen"} +1 (a counter over all of Kinference's traffic, not a receipt for this request; shown, not scored)
-- step 3: both copies busy, a tenant that may not use the provider
…
[provider-burst.sh] send step-3: request kpg-1795957365-aea38530-step-3, HTTP 403, x-inference-pod '', destination none, rule burst-to-provider
…
  preconditions: copy-a above 2 before=settled, copy-b above 2 before=settled, copy-a above 2 after=settled, copy-b above 2 after=settled
  provider stand-in log for kpg-1795957365-aea38530-step-3, between markers kpg-mark-d2ef6abb4dd815bc86654697549920eb-before-step-3 and kpg-mark-dfe06242194ce39c3a35a85cbee049df-after-step-3: absent (absent: it received nothing; uncovered: the log does not hold both markers in order, so it cannot show that)
[pass] step 3: expected refused (HTTP 403) by rule burst-to-provider, nothing sent to the provider stand-in; got none (HTTP 403, rule burst-to-provider); Kinference reported: every candidate was excluded by rule `burst-to-provider` (per the policy: both copies had more than 2 queued prompts, so avoid-busy-replicas dropped both, and restricted-stays-local drops the provider stand-in for burst-restricted; nothing was left and onEmpty is Reject, so the request fails closed)
  decision outcome (kinference_policy_decisions_total): {outcome="rejected_on_empty"} +1 (a counter over all of Kinference's traffic, not a receipt for this request; shown, not scored)
…
== summary (Kinference 0.1.0-alpha.8; timings are simulated)
required check: provider-burst step 1: every copy idle, a burst-app request is served locally: pass
required check: provider-burst step 2: every copy busy, a burst-app request is served by the provider stand-in: pass
required check: provider-burst step 3: every copy busy, a burst-restricted request is refused naming the rule and the provider stand-in receives nothing: pass
result: all 3 required check(s) passed (findings are reported, never scored)
```

## 7. Clean up

To leave the cluster for another demo, point the pool at that demo's policy, for
example `just demo routing-policy policy-apply`. This demo added nothing else to the
cluster.

If you edited `policies/provider-burst.yaml` and want to run the scenario again, restore
it from the top of the playground with
`git checkout -- demos/provider-burst/policies/provider-burst.yaml`, then run
`just demo provider-burst policy-apply`.

When you are done with the playground:

```bash
just demo provider-burst uninstall     # deletes everything the playground recorded, and nothing else
just demo provider-burst cluster-down  # deletes the playground VM (existing: deletes nothing)
```

`uninstall` and `cluster-down` act on the shared cluster, so they remove it for every
demo. The routing-policy README's [clean up](../routing-policy/README.md#9-clean-up)
section says what each one keeps.

## Troubleshooting

- **The scenario stops with "the scenarios run only while the provider-burst policy as
  shipped ... is attached".** The message names the policy in effect now. Restore and
  apply this demo's policy as in section 7.
- **Step 2 or 3 is inconclusive with a precondition `timeout`.** The held requests did
  not push Kinference's queue reading above 2 on both copies in time. Run the scenario
  again; if it keeps happening, check `just demo provider-burst status`.
- For anything about the cluster itself, see the routing-policy README's
  [troubleshooting](../routing-policy/README.md#troubleshooting) section.
