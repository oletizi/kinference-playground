# Batch work only where there is room, with Kinference

> **This is a teaching demo, not a deployment blueprint.** It takes deliberate shortcuts
> to keep the mechanics legible, and the model servers are simulated. Do not run this
> configuration in a real environment. The shortcuts the playground shares are listed in
> the routing-policy demo's [PRODUCTION-NOTES.md](../routing-policy/PRODUCTION-NOTES.md);
> this demo adds none of its own.
>
> **Timings are simulated.** The model servers are simulators (llm-d-inference-sim), so
> nothing here is a performance figure.

Kinference is an inference control plane for Kubernetes and vLLM. Platform teams often
run batch jobs and interactive traffic on the same model servers. They want batch work
to use only a copy with room to spare, and to be turned away when no copy has room,
rather than pile onto copies that are already loaded. Interactive requests should still
be served.

One Kinference policy can say that. This demo gives you that policy and one scenario
that shows each part:

- the policy, [`policies/batch-headroom.yaml`](policies/batch-headroom.yaml);
- `kinfctl`, Kinference's own policy checker, run before the policy is applied;
- the `batch-headroom` scenario, which loads the copies, sends three requests and prints
  where each one went and why.

It runs on the same playground cluster as the other demos, on its two simulated local
copies (`copy-a` and `copy-b`). It adds nothing to that cluster.

All commands below run from the repository root with `just demo batch-headroom <target>`.
To list the targets: `just demo batch-headroom default`. Policy file arguments are
relative to `demos/batch-headroom/`.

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
just demo batch-headroom config        # creates config.local.env at the top from the example, then prints it
just demo batch-headroom prereqs       # checks tools, installs kinfctl to .state/bin
just demo batch-headroom cluster-up    # creates (or reuses) the cluster for your PROVIDER
just demo batch-headroom install       # installs the gateway, Kinference and the copies
just demo batch-headroom status        # what is installed, readiness, which policy is in effect
```

Some demos add their own model servers to the shared cluster. This one does not, so its
additions targets only say so:

```bash
just demo batch-headroom additions-install   # prints that batch-headroom has no additions
just demo batch-headroom additions-remove    # prints that batch-headroom has no additions
```

## 2. Read the policy

```bash
just demo batch-headroom listing       # prints the policy's rules (its spec.rules)
```

Batch work is marked by tenant: a request whose `x-tenant` header is `batch-jobs` is
batch work, and `batch-interactive` is interactive work. The client sets that header; it
is not authentication. The policy has two rules. In words:

- **`batch-needs-headroom`**, for `batch-jobs`:
  - **Consider** the local copies for the requested model.
  - **Exclude** any copy with more than two queued prompts (`no-headroom`).
  - **Select** the remaining copy with the lowest predicted time to first token.
  - **If nothing is left**, reject the request (`onEmpty: Reject`).
- **`interactive`**, for `batch-interactive`: consider the local copies, exclude
  nothing, and select the one with the lowest predicted time to first token. Its
  `onEmpty: Reject` applies only when no local copy exists at all; it is stated in the
  file because Kinference fills it in when it is left out, and the scenario compares
  the policy in the cluster with the file.

Requests no rule matches are served locally (`unmatched: ServeLocal`). The policy has no
provider in it, so batch work never leaves the cluster either.

The scenario is written for this policy as shipped, and its explanations describe these
rules. It checks the policy in effect against the shipped policy's spec (a fixed hash)
and refuses to run against any other policy, an edited copy of this file included. To
experiment, copy the file, change the copy, and check it with `policy-check`. To run the
scenario again afterwards, restore the shipped policy (section 8).

## 3. Check the policy

```bash
just demo batch-headroom policy-check
```

`policy-check` runs `kinfctl check` twice and prints `kinfctl`'s own output: on the
policy alone, then against the pool installed in your cluster. Exit code `0` means
`kinfctl` found nothing to fix. The routing-policy README's
[check section](../routing-policy/README.md#6-check-the-policy) explains the other codes.

## 4. Apply the policy

```bash
just demo batch-headroom policy-apply
```

`policy-apply` checks the file against the pool, applies it, points the pool's
`spec.policyRef` at it and waits until Kinference has adopted it. The pool has one
policy at a time, so this replaces whichever policy was attached before, for example
another demo's. To go back to the routing-policy demo, run
`just demo routing-policy policy-apply`. `status` shows which policy is in effect.

## 5. Run the scenario

```bash
just demo batch-headroom run
```

The scenario port-forwards to the gateway, the simulators and Kinference's admin port
(all on `127.0.0.1`), waits until both copies are idle, then runs three steps. Each is a
required check.

1. **copy-a over the limit, copy-b with room.** A `batch-jobs` request is served by
   `copy-b`.
2. **Both copies over the limit.** A `batch-jobs` request is refused with HTTP 403
   naming the rule, and neither copy receives it.
3. **Both copies still over the limit.** A `batch-interactive` request is served by a
   local copy.

The scenario keeps a copy over the limit with a replenishing hold. Six client loops send
short requests (30 words, `max_tokens` 30, not streamed) straight to the copy, not
through Kinference, and each loop sends the next as soon as the last completes. Each
copy runs one request at a time, so the queue stays full for as long as the hold runs,
and a request queued behind it still completes. A one-off batch of held requests would
drain, and the copies would not stay loaded through step 3.

Before each request the scenario waits until Kinference's queue reading has settled on
the intended side of the limit, and it reads the queue again right after. If the reading
changed around the request, the step is inconclusive.

## 6. How to read the report

Each step prints a line such as `[pass] step 2: expected ...; got ...`.

- **Where a request went** comes only from its own response, never from an expectation,
  a log or a counter. A served response names its pod in the `x-inference-pod` header. A
  refusal is a 403 whose body names the rule. In a recorded run on these pins,
  Kinference reported: "every candidate was excluded by rule `batch-needs-headroom` (onEmpty: Reject)".
- **"Neither copy receives it"** in step 2 rests on two things. The first is
  Kinference's refusal. The second is each copy's own log, checked by request ID: the
  batch rule considers only the two copies, so they are every place the request could
  have gone. A log can only show that a request is missing if it covers the whole time
  around it, and a loaded copy's log is large and rotates. So the scenario sends one
  marker request straight to each copy before the step's request, and one after, and
  each log must hold its two markers in order. If either marker is missing from a copy's
  log, the step is inconclusive. If the request ID is in a copy's log, the step fails.
- **Step 3's 2xx shows only that interactive work was served locally while every copy
  was over the batch limit.** It is not a latency guarantee, QoS scheduling, or
  protection of interactive performance. The interactive request waits in the same queue
  as the held work; the report says nothing about how long.
- `per the policy:` marks the policy's reading: why the policy should have sent the
  request there. `Kinference reported:` marks Kinference's own words, used only when it
  refused a request and named the rule. Kinference gives no reason for a 200.
- **Required checks** are `pass`, `fail` or `inconclusive`. `inconclusive` means the
  scenario could not establish that the conditions held (a queue did not settle, a
  destination could not be read, a log was not covered), so it claims nothing either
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
differ from run to run. Progress lines (starting with `[batch-headroom.sh]`) are trimmed
where marked with `…`, except the lines that start a hold or send a step's request;
every other line is as the scenario printed it.

```text
== scenario batch-headroom (context kind-pg-accept, namespace kinference-playground)
Kinference 0.1.0-alpha.8. The model servers are simulators: every timing here is simulated, not a measurement of real inference.
policy in effect: batch-headroom (spec sha256 62886f898d46181e36ac09e217399ddf7bdd30b428bbe1d127dfb3082386cdcb), attached=yes adopted=yes
The batch-headroom policy (batch-headroom, spec sha256 62886f898d46181e36ac09e217399ddf7bdd30b428bbe1d127dfb3082386cdcb) is in effect: attached to pool inference-pool and adopted by Kinference
…
-- start: both copies idle (copy-a idle=settled, copy-b idle=settled)
-- step 1: copy-a over the limit, copy-b with room to spare
[batch-headroom.sh] holding 6 replenishing request loops on copy-a (30-word requests, max_tokens 30, each re-sent as it completes; sent to its Service, not through the gateway)
…
[batch-headroom.sh] send step-1: request kpg-1795958542-204094f5-step-1, HTTP 200, x-inference-pod 'copy-b-75ffdbd799-g64kx', destination copy-b
…
  preconditions: copy-a idle at start=settled, copy-b idle at start=settled, copy-a above 2 before=settled, copy-b below 2 before=settled, copy-a above 2 after=settled, copy-b below 2 after=settled
[pass] step 1: expected copy-b, the copy with room to spare; got copy-b (HTTP 200); per the policy: copy-a had more than 2 queued prompts, so no-headroom dropped it; copy-b had room to spare and was the only candidate left
  decision outcome (kinference_policy_decisions_total): {outcome="chosen"} +1 (a counter over all of Kinference's traffic, not a receipt for this request; shown, not scored)
-- step 2: both copies over the limit, a batch-jobs request
[batch-headroom.sh] holding 6 replenishing request loops on copy-b (30-word requests, max_tokens 30, each re-sent as it completes; sent to its Service, not through the gateway)
…
[batch-headroom.sh] send step-2: request kpg-1795958594-f8ffb005-step-2, HTTP 403, x-inference-pod '', destination none, rule batch-needs-headroom
…
  preconditions: copy-a above 2 before=settled, copy-b above 2 before=settled, copy-a above 2 after=settled, copy-b above 2 after=settled
  copy-a log for kpg-1795958594-f8ffb005-step-2, between markers kpg-mark-1be1d1f97b5172591390296548657d4f-before-step-2-copy-a and kpg-mark-a1460c3f2de8c9c30f69123bd9223690-after-step-2-copy-a: absent
  copy-b log for kpg-1795958594-f8ffb005-step-2, between markers kpg-mark-a885e43ebc45d37b0b1f0d520b6a6d82-before-step-2-copy-b and kpg-mark-c85a8dcd4955707ddb510343ef55fd1a-after-step-2-copy-b: absent
  (absent: the copy received nothing; uncovered: its log does not hold both markers in order, so it cannot show that)
[pass] step 2: expected refused (HTTP 403) by rule batch-needs-headroom, nothing sent to either copy; got none (HTTP 403, rule batch-needs-headroom); Kinference reported: every candidate was excluded by rule `batch-needs-headroom` (per the policy: both copies had more than 2 queued prompts, so no-headroom dropped both; the batch rule considers local copies only, so nothing was left and onEmpty is Reject)
  decision outcome (kinference_policy_decisions_total): {outcome="rejected_on_empty"} +1 (a counter over all of Kinference's traffic, not a receipt for this request; shown, not scored)
-- step 3: both copies still over the limit, a batch-interactive request
…
[batch-headroom.sh] send step-3: request kpg-1795958650-f8a3e782-step-3, HTTP 200, x-inference-pod 'copy-a-8566b7d85d-ggdkm', destination copy-a
…
  preconditions: copy-a above 2 before=settled, copy-b above 2 before=settled, copy-a above 2 after=settled, copy-b above 2 after=settled
[pass] step 3: expected a local copy (copy-a or copy-b); got copy-a (HTTP 200); per the policy: the interactive rule excludes nothing, so both copies stayed candidates although both had more than 2 queued prompts, and select took the one with the lower predicted time to first token
  This shows only that interactive work was served locally while every copy was over the batch limit: not a latency guarantee, QoS scheduling, or protection of interactive performance.
  decision outcome (kinference_policy_decisions_total): {outcome="chosen"} +1 (a counter over all of Kinference's traffic, not a receipt for this request; shown, not scored)
…
== summary (Kinference 0.1.0-alpha.8; timings are simulated)
required check: batch-headroom step 1: copy-a over the limit, a batch-jobs request is served by copy-b, the copy with room to spare: pass
required check: batch-headroom step 2: every copy over the limit, a batch-jobs request is refused naming the rule and neither copy receives it: pass
required check: batch-headroom step 3: every copy over the limit, a batch-interactive request is served by a local copy: pass
result: all 3 required check(s) passed (findings are reported, never scored)
```

## 7. Limits

- Batch work is marked by the `x-tenant` header, which the client sets. A client that
  sends another tenant is not treated as batch work.
- QoS is cluster-wide in alpha.8 (the chart's `extension.qos` value), not per request, so the demo marks batch work by tenant.
- "Room to spare" is the queue reading only: a copy with more than two queued prompts is
  excluded. The policy does not exclude on Kinference's KV-cache reading. On these
  simulators, in a recorded run, that reading moved only from 0 to about 0.005 (a
  fraction of the simulated cache) with one request running, too little to tell a loaded
  copy from a spare one.
- The load goes straight to the copies' Services, not through the gateway. That keeps
  each step's routing decision to its one request; it is not how batch jobs would arrive
  in use.
- Step 3 says nothing about how long interactive work waits, or about protecting it
  (section 6).
- One model, two copies, one hold shape. Copies whose queue sits near the limit of two
  are not tested.

## 8. Clean up

To leave the cluster for another demo, point the pool at that demo's policy, for
example `just demo routing-policy policy-apply`. This demo added nothing else to the
cluster.

If you edited `policies/batch-headroom.yaml` and want to run the scenario again, restore
it from the top of the playground with
`git checkout -- demos/batch-headroom/policies/batch-headroom.yaml`, then run
`just demo batch-headroom policy-apply`.

When you are done with the playground:

```bash
just demo batch-headroom uninstall     # deletes everything the playground recorded, and nothing else
just demo batch-headroom cluster-down  # deletes the playground VM (existing: deletes nothing)
```

`uninstall` and `cluster-down` act on the shared cluster, so they remove it for every
demo. The routing-policy README's [clean up](../routing-policy/README.md#9-clean-up)
section says what each one keeps.

## Troubleshooting

- **The scenario stops with "the scenarios run only while the batch-headroom policy as
  shipped ... is attached".** The message names the policy in effect now. Restore and
  apply this demo's policy as in section 8.
- **A step is inconclusive with a precondition `timeout`.** The hold did not push
  Kinference's queue reading above 2 on a copy in time, or step 1's spare copy did not
  settle at or below it. Run the scenario again; if it keeps happening, check
  `just demo batch-headroom status`.
- **Step 2 is inconclusive with a copy log `uncovered`.** That copy's log did not hold
  both markers in order, for example because it rotated during the step or the copy
  restarted. Run the scenario again.
- For anything about the cluster itself, see the routing-policy README's
  [troubleshooting](../routing-policy/README.md#troubleshooting) section.
