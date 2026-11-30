# Simple prompts to a less expensive model, with Kinference

> **This is a teaching demo, not a deployment blueprint.** It takes deliberate shortcuts
> to keep the mechanics legible, and the model servers are simulated. Do not run this
> configuration in a real environment. The shortcuts the playground shares are listed in
> the routing-policy demo's [PRODUCTION-NOTES.md](../routing-policy/PRODUCTION-NOTES.md);
> this demo adds none of its own.
>
> **Timings are simulated.** The model servers are simulators (llm-d-inference-sim), so
> nothing here is a performance figure.

Kinference is an inference control plane for Kubernetes and vLLM. Buoyant's example on
[kinference.ai](https://kinference.ai/), "Send the simple prompts to less expensive
models", is a policy rule that matches simple prompts asking for an expensive model,
considers both that model and a less expensive one, and selects with
`minimize: PredictedTTFT`: the copy with the lowest predicted time to first token. This
demo runs a policy of that shape:
[`policies/cheaper-model.yaml`](policies/cheaper-model.yaml). A request the rule
matches, asking for the standard model, is served by the cheaper model, because both
models are considered and the cheaper copy has the lower predicted time to first token.
A request the rule does not match keeps the model it asked for. The `simple-prompts`
scenario sends three requests to show it.

**What this demo claims, and what it does not.** "Cheaper" and "less expensive" are
illustrative labels: two simulator model names and two routing profiles establish neither
real cost nor answer quality. Buoyant's example matches prompts by complexity; this demo
matches a tenant in its place. The tenant match stands in for identifying a simple
prompt. The routing profiles' numbers are configured, simulated values, not performance
figures.

The demo adds one simulated model server to the playground cluster:

| Simulator | Serves (`--model`) | Worker set | Routing profile | Role here |
|---|---|---|---|---|
| `copy-a`, `copy-b` | `sim-model` | `copy-a`, `copy-b` | `default` | the standard model (the base install's copies) |
| `small-a` | `sim-model-small` | `small-a` | `smaller-model` | the cheaper model (this demo's addition) |

A worker set's routing profile holds the coefficients Kinference predicts its time to
first token from. The base values ([`base/values/kinference.yaml`](../../base/values/kinference.yaml))
define `smaller-model` as a copy of the chart's `default` profile with `base_ms` and the
per-token prefill coefficient halved, so it predicts an earlier first token for the same
prompt. `small-a`'s simulated prefill is faster to match (`--prefill-overhead` 100 ms
instead of 200 ms, `--prefill-time-per-token` 1 ms instead of 2 ms), so the predictions
and the simulator agree on which copy answers sooner. The other demos' worker sets keep
the `default` profile.

Every scenario request asks for `sim-model`. The tenant is the `x-tenant` header, which
the client sets; it is not authentication.

All commands below run from the repository root with `just demo cheaper-model <target>`.
To list the targets: `just demo cheaper-model default`. Policy file arguments are
relative to `demos/cheaper-model/`.

## Pinned versions

The demo uses the playground's pins in [`base/pins.env`](../../base/pins.env): Kinference
0.1.0-alpha.8 (charts, image and `kinfctl`) and llm-d-inference-sim v1.2.0, pinned by
digest. The routing-policy README's [pinned versions](../routing-policy/README.md#pinned-versions)
table lists the rest. A different version may behave differently: the predictions and
the sample report below were recorded on these pins.

## 1. Set up the cluster

If you already have a playground cluster from another demo, skip the first block: this
demo uses the same install. The `smaller-model` profile is part of the base values: on a
cluster installed from an earlier checkout, run `just demo cheaper-model install` again,
which upgrades the Kinference release to the current values.

Otherwise, the steps are the same for every demo. The routing-policy README explains
each one in detail, including which `PROVIDER` to choose
([prerequisites](../routing-policy/README.md#1-prerequisites) and
[configuration](../routing-policy/README.md#2-configure)).

```bash
just demo cheaper-model config        # creates config.local.env at the top from the example, then prints it
just demo cheaper-model prereqs       # checks tools, installs kinfctl to .state/bin
just demo cheaper-model cluster-up    # creates (or reuses) the cluster for your PROVIDER
just demo cheaper-model install       # installs the gateway, Kinference, the copies and the provider stand-in
```

Then add this demo's cheaper model server to the shared cluster:

```bash
just demo cheaper-model additions-install   # adds small-a, its worker set, and it as a pool destination
just demo cheaper-model status              # what is installed, readiness, which policy is in effect
```

`additions-install` applies the manifest in [`additions/`](additions/), records each
object it creates under this demo's name, appends the `small-a` worker set to the pool's
destinations without touching the existing ones, and waits until the worker set is ready
and the pool has resolved it. It refuses, changing nothing, if an object of the same name
already exists and the playground did not create it for this demo. Running it again
changes nothing.

**While `small-a` rolls out or is removed, the other demos' scenarios stop with an error
instead of running.** Every scenario port-forwards every playground simulator, and a
simulator that is still starting or is going away cannot be forwarded, so a scenario
started at that moment fails closed. Run it again once `additions-install` or
`additions-remove` has finished.

## 2. Read the policy

```bash
just demo cheaper-model listing   # the policy's rules (its spec.rules)
```

**`cheaper-model`** has one rule, **`simple-consider-cheaper`**, in Buoyant's shape:

- It matches a request that asks for `sim-model` **and** comes from tenant `cheap-app`:
  both are in one match entry, so both must hold.
- It considers both models, `sim-model-small` and `sim-model`, on local backends, and
  selects the copy with the lowest predicted time to first token
  (`minimize: PredictedTTFT`). `small-a`'s profile predicts lower than the copies', so a
  matching request goes to `small-a`.
- It ends with `onEmpty: Reject`, which applies only when no worker serves the models it
  considers. It is stated in the file because Kinference fills it in when it is left
  out, and the scenario compares the policy in the cluster with the file.

Requests the rule does not match are served locally with the model they asked for
(`unmatched: ServeLocal`). The scenario is written for the policy as shipped, and its
explanations describe this rule. It checks the policy in effect against the shipped
policy's spec (a fixed hash) and refuses to run against any other policy, an edited copy
of the file included. To experiment, copy the file, change the copy, and check it with
`policy-check`.

## 3. Check the policy

```bash
just demo cheaper-model policy-check
```

`policy-check` runs `kinfctl check` twice and prints `kinfctl`'s own output: on the
policy alone, then against the pool installed in your cluster. Exit code `0` means
`kinfctl` found nothing to fix. The routing-policy README's
[check section](../routing-policy/README.md#6-check-the-policy) explains the other codes.

## 4. Apply the policy

```bash
just demo cheaper-model policy-apply
```

`policy-apply` checks the file against the pool, applies it, points the pool's
`spec.policyRef` at it and waits until Kinference has adopted it. The pool carries one
policy at a time, so applying this one replaces whichever policy was attached before,
another demo's included. `status` shows which policy is in effect.

## 5. Run the simple-prompts scenario

```bash
just demo cheaper-model policy-apply
just demo cheaper-model run simple-prompts
```

The scenario port-forwards to the gateway, the simulators and Kinference's admin port
(all on `127.0.0.1`), clears every simulator's cache, then sends three requests. Each is
a required check, and each prompt is unique to its step.

| Step | Tenant | Prompt | Expected |
|---|---|---|---|
| 1 | `cheap-app` | "simple prompt check one" | `small-a` |
| 2 | `cheap-app` | a five-turn conversation, 300 words | `small-a` |
| 3 | `research` | a five-turn conversation of the same shape, other words | a standard copy (`copy-a` or `copy-b`) |

Steps 1 and 2 match the rule, so all three simulators are candidates and the lowest
prediction wins. Step 3 matches no rule, so only the copies serving `sim-model` are
candidates.

Before each request the scenario waits until every simulator is idle on two reads a few
seconds apart (nothing waiting or running on it, and Kinference's queue reading for it at
0). Right after the request it reads them again and compares their pods with the pods it
read before. If the cache clearing could not be verified, or anything changed around the
request, the step is inconclusive.

## 6. How to read the report

Each step prints a line such as `[pass] step 1: expected ...; got ...`.

- **Where a request went** comes only from its own response, never from an expectation
  or a counter. A served response names its pod in the `x-inference-pod` header, which
  the simulator sets itself.
- `per the policy:` marks the policy's reading: why the policy should have sent the
  request there.
- **Required checks** are `pass`, `fail` or `inconclusive`. `inconclusive` means the
  scenario could not establish that the conditions held, so it claims nothing either way.
  A failed or inconclusive step explains itself with `the policy intended:`, not `per the
  policy:`, because that is not what happened.
- **The predicted time to first token line** shows each candidate's prediction for the
  step's request, from Kinference's `kinference_predicted_ttft_ms` metric, read before
  and after the request. `none` means the simulator was not a candidate. The line is
  shown only when exactly one routing decision fell between the two reads; otherwise it
  says `not shown` and why. It is shown and never scored.
- **Capability findings** are reported and never scored: what the response's model field
  names for a request `small-a` served (it names `sim-model-small`, though the request
  asked for `sim-model`).
- **The rule matches line** shows how Kinference's `kinference_policy_rule_matches_total`
  counter moved. It counts all of Kinference's traffic, so it is shown and never scored.
- The exit code is `0` only when every required check passed, and `1` otherwise. A
  scenario that stops with an `[error]` line (another policy in effect, the additions
  missing, a port taken) also exits 1 and prints no summary.

## Sample report

This sample is a recorded run on these pins: an acceptance run of the simple-prompts
scenario, with `PROVIDER=existing` on a kind cluster made for it, which is why the context
in its header is `kind-pg-accept`; with `lima` or `libvirt` the context is
`kinference-playground`. It is one run; pod names and request IDs differ from run to
run. Progress lines (starting with `[simple-prompts.sh]`) are trimmed where marked with
`…`, except the cache clearing and the lines that send a step's request; every other
line is as the scenario printed it.

```text
== scenario simple-prompts (context kind-pg-accept, namespace kinference-playground)
Kinference 0.1.0-alpha.8. The model servers are simulators: every timing here is simulated, not a measurement of real inference.
policy in effect: cheaper-model (spec sha256 d50b61d4444771742f7583ae74ff7ed667c87eb79e7f8a604e62ca66254debc8), attached=yes adopted=yes
The cheaper-model policy (cheaper-model, spec sha256 d50b61d4444771742f7583ae74ff7ed667c87eb79e7f8a604e62ca66254debc8) is in effect: attached to pool inference-pool and adopted by Kinference
…
-- before the first step: clear every simulator's cache
[simple-prompts.sh] reset_caches: 3 of 3 simulators awake after sleep and wake_up (copy-a copy-b small-a); Kinference index 0 block(s) (need 0): verified
-- step 1: a short cheap-app prompt
…
[simple-prompts.sh] send simple-1: request kpg-1796011487-2b920c27-simple-1, HTTP 200, x-inference-pod 'small-a-db555f4fb-pmctx', destination small-a
…
  preconditions: caches reset=verified, copy-a idle before=settled, copy-b idle before=settled, small-a idle before=settled, copy-a idle after=settled, copy-b idle after=settled, small-a idle after=settled, pods unchanged=settled
[pass] step 1: expected small-a (sim-model-small); got small-a (HTTP 200); per the policy: tenant cheap-app asked for sim-model, so simple-consider-cheaper matched: it considers sim-model-small and sim-model and selects the copy with the lowest predicted time to first token, and small-a's routing profile (smaller-model) predicts lower
  rule matches (kinference_policy_rule_matches_total): {rule="simple-consider-cheaper"} +1 (a counter over all of Kinference's traffic; shown, not scored)
  predicted time to first token (kinference_predicted_ttft_ms; shown, not scored): copy-a 401 ms, copy-b 401 ms, small-a 200 ms
  response model field: names sim-model-small, the model small-a serves, not sim-model (a capability finding: reported, never scored)
-- step 2: a five-turn cheap-app conversation
…
[simple-prompts.sh] send simple-2: request kpg-1796011514-27585eb4-simple-2, HTTP 200, x-inference-pod 'small-a-db555f4fb-pmctx', destination small-a
…
  preconditions: caches reset=verified, copy-a idle before=settled, copy-b idle before=settled, small-a idle before=settled, copy-a idle after=settled, copy-b idle after=settled, small-a idle after=settled, pods unchanged=settled
[pass] step 2: expected small-a (sim-model-small); got small-a (HTTP 200); per the policy: tenant cheap-app asked for sim-model, so simple-consider-cheaper matched: it considers sim-model-small and sim-model and selects the copy with the lowest predicted time to first token, and small-a's routing profile (smaller-model) predicts lower
  rule matches (kinference_policy_rule_matches_total): {rule="simple-consider-cheaper"} +1 (a counter over all of Kinference's traffic; shown, not scored)
  predicted time to first token (kinference_predicted_ttft_ms; shown, not scored): copy-a 459 ms, copy-b 459 ms, small-a 200 ms
  response model field: names sim-model-small, the model small-a serves, not sim-model (a capability finding: reported, never scored)
-- step 3: the same kind of conversation from tenant research
…
[simple-prompts.sh] send simple-3: request kpg-1796011540-836f62cc-simple-3, HTTP 200, x-inference-pod 'copy-b-75ffdbd799-42gx7', destination copy-b
…
  preconditions: caches reset=verified, copy-a idle before=settled, copy-b idle before=settled, small-a idle before=settled, copy-a idle after=settled, copy-b idle after=settled, small-a idle after=settled, pods unchanged=settled
[pass] step 3: expected a standard copy (copy-a or copy-b, sim-model); got copy-b (HTTP 200); per the policy: tenant research matches no rule, so the request is served locally with the model it asked for (unmatched: ServeLocal)
  rule matches (kinference_policy_rule_matches_total): no outcome moved (a counter over all of Kinference's traffic; shown, not scored)
  predicted time to first token (kinference_predicted_ttft_ms; shown, not scored): copy-a 459 ms, copy-b 459 ms, small-a none
== summary (Kinference 0.1.0-alpha.8; timings are simulated)
required check: cheaper-model simple-prompts step 1: a short cheap-app request for sim-model is served by small-a (sim-model-small): pass
required check: cheaper-model simple-prompts step 2: a multi-turn cheap-app conversation for sim-model is served by small-a (sim-model-small): pass
required check: cheaper-model simple-prompts step 3: the same kind of conversation from tenant research keeps sim-model on a standard copy: pass
capability finding: cheaper-model simple-prompts step 1: the response's model field, for a request for sim-model served by small-a: names sim-model-small, the model small-a serves, not sim-model
capability finding: cheaper-model simple-prompts step 2: the response's model field, for a request for sim-model served by small-a: names sim-model-small, the model small-a serves, not sim-model
result: all 3 required check(s) passed (findings are reported, never scored)
```

## 7. Limits

- Every request is sent with every simulator idle, so the scenario shows how the
  profiles' predictions decide between the models, not how load on the workers affects
  the choice.
- The predictions come from the routing profiles' configured coefficients over simulated
  model servers. Simulated timings rank nothing about real models.
- A tenant decides whether the rule matches; the scenario says nothing about which
  prompts are simple.
- One standard model on two copies, and one cheaper model on one simulator.

## 8. Clean up

To leave the cluster for another demo, point the pool at that demo's policy, for example
`just demo routing-policy policy-apply`, and remove this demo's simulator:

```bash
just demo cheaper-model additions-remove   # removes small-a and its worker set, and takes it out of the pool
```

`additions-remove` removes only what `additions-install` recorded for this demo: first
`small-a` as a pool destination, then its objects, and then it waits until its pod is
gone. The base destinations are left as they are. While it runs, the other demos'
scenarios fail closed (section 1). The `smaller-model` profile stays in Kinference's
configuration; no worker set uses it once `small-a` is gone.

If you edited the policy file and want to run the scenario again, restore it from the top
of the playground with `git checkout -- demos/cheaper-model/policies/cheaper-model.yaml`,
then apply it again with `policy-apply`.

When you are done with the playground:

```bash
just demo cheaper-model uninstall     # deletes everything the playground recorded, and nothing else
just demo cheaper-model cluster-down  # deletes the playground VM (existing: deletes nothing)
```

`uninstall` and `cluster-down` act on the shared cluster, so they remove it for every
demo. The routing-policy README's [clean up](../routing-policy/README.md#9-clean-up)
section says what each one keeps.

## Troubleshooting

- **The scenario stops with "the scenarios run only while the cheaper-model policy as
  shipped ... is attached".** The message names the policy in effect now. Apply the
  cheaper-model policy (section 4).
- **The scenario stops saying it needs cheaper-model's additions.** Run
  `just demo cheaper-model additions-install` (section 1).
- **A step is inconclusive with a precondition `timeout`, `changed` or `unverified`.** A
  simulator was not idle before the request, something changed around it, or the cache
  clearing could not be verified. Run the scenario again.
- **Steps 1 and 2 go to a standard copy.** Check that `small-a`'s worker set uses the
  `smaller-model` profile and that Kinference was installed with the current base values
  (section 1).
- For anything about the cluster itself, see the routing-policy README's
  [troubleshooting](../routing-policy/README.md#troubleshooting) section.
