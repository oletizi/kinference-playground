# A smaller model for small requests, with Kinference

> **This is a teaching demo, not a deployment blueprint.** It takes deliberate shortcuts
> to keep the mechanics legible, and the model servers are simulated. Do not run this
> configuration in a real environment. The shortcuts the playground shares are listed in
> the routing-policy demo's [PRODUCTION-NOTES.md](../routing-policy/PRODUCTION-NOTES.md);
> this demo adds none of its own.
>
> **Timings are simulated.** The model servers are simulators (llm-d-inference-sim), so
> nothing here is a performance figure.

Kinference is an inference control plane for Kubernetes and vLLM. A platform team that
serves a standard model may want small requests answered by a smaller model instead.
This demo shows a Kinference policy for that:
[`policies/cheaper-model-size.yaml`](policies/cheaper-model-size.yaml) sends a request to
the small model when it fits within that model's limits, and any larger request keeps
the model it asked for. The `size` scenario sends six requests on either side of the
bounds.

**What this demo claims, and what it does not.** Throughout, "less expensive" is an
illustrative assumption: two simulator model names, one called small, establish neither
real cost nor equivalent answer quality. Request size is the chosen heuristic: it is not
evidence that a prompt is simple, or that the small model suits it.

The demo adds one simulated model server to the playground cluster:

| Simulator | Serves (`--model`) | Worker set | Role here |
|---|---|---|---|
| `copy-a`, `copy-b` | `sim-model` | `copy-a`, `copy-b` | the standard model (the base install's copies) |
| `small-a` | `sim-model-small` | `small-a` | the small model (this demo's addition) |

All three run the same simulator settings, so their simulated timings are the same.
Every scenario request asks for `sim-model`, as tenant `cheap-app` (the `x-tenant`
header, which the client sets; it is not authentication).

All commands below run from the repository root with `just demo cheaper-model <target>`.
To list the targets: `just demo cheaper-model default`. Policy file arguments are
relative to `demos/cheaper-model/`.

## Pinned versions

The demo uses the playground's pins in [`base/pins.env`](../../base/pins.env): Kinference
0.1.0-alpha.8 (charts, image and `kinfctl`) and llm-d-inference-sim v1.2.0, pinned by
digest. The routing-policy README's [pinned versions](../routing-policy/README.md#pinned-versions)
table lists the rest. A different version may behave differently: the token counts and
the sample report below were recorded on these pins.

## 1. Set up the cluster

If you already have a playground cluster from another demo, skip the first block: this
demo uses the same install.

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

Then add this demo's small model server to the shared cluster:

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
just demo cheaper-model listing   # the size policy's rules (its spec.rules)
```

**`cheaper-model-size`** has two rules, for tenant `cheap-app`:

- **`small-requests`** matches a request whose prompt is under 100 input tokens (as
  Kinference counts them) **and** whose `max_tokens` is under 50: both bounds are in one
  match entry, so both must hold. It considers only `sim-model-small` on local backends,
  and selects the one with the lowest predicted time to first token.
- **`standard`** matches every other `cheap-app` request and considers the model the
  request asked for (`fromRequest: true`), so it keeps `sim-model`.
- Both rules end with `onEmpty: Reject`, which applies only when no worker serves the
  model they consider. It is stated in the file because Kinference fills it in when it
  is left out, and the scenario compares the policy in the cluster with the file.

Requests no rule matches are served locally (`unmatched: ServeLocal`). The scenario is
written for the policy as shipped, and its explanations describe these rules. It checks
the policy in effect against the shipped policy's spec (a fixed hash) and refuses to run
against any other policy, an edited copy of the file included. To experiment, copy the
file, change the copy, and check it with `policy-check`.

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

## 5. Run the size scenario

```bash
just demo cheaper-model policy-apply
just demo cheaper-model run size
```

The scenario port-forwards to the gateway, the simulators and Kinference's admin port
(all on `127.0.0.1`), then sends six requests. Each is a required check.

| Step | Prompt | `max_tokens` | Expected |
|---|---|---|---|
| 1 | "size check one" | 3 | `small-a` |
| 2 | 110 words | 3 | a standard copy (`copy-a` or `copy-b`) |
| 3 | "size check three" | 200 | a standard copy |
| 4 | "size check four" | 49 | `small-a` |
| 5 | "size check five" | 50 | a standard copy |
| 6 | 80 words | 3 | `small-a` |

The client sets `max_tokens`, so its bound is tested exactly: 49 is under 50, and 50 is
not. The input bound is tested with a margin. In a recorded run on these pins the
simulator counted the 110-word prompt as 115 tokens and the 80-word prompt as 85, about
15 tokens either side of 100. The scenario does not read the token count the policy
matched on, so it does not test 99 and 100, and the demo claims nothing about the exact
boundary.

Before each request the scenario waits until every simulator is idle on two reads a few
seconds apart (nothing waiting or running on it, and Kinference's queue reading for it at
0). Right after the request it reads them again and compares their pods with the pods it
read before. If anything changed around the request, the step is inconclusive.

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
- **Capability findings** are reported and never scored: what the response's model field
  names for a request `small-a` served (it names `sim-model-small`, though the request
  asked for `sim-model`).
- **The rule matches line** shows how Kinference's `kinference_policy_rule_matches_total`
  counter moved. It counts all of Kinference's traffic, so it is shown and never scored.
- The exit code is `0` only when every required check passed, and `1` otherwise. A
  scenario that stops with an `[error]` line (another policy in effect, the additions
  missing, a port taken) also exits 1 and prints no summary.

## Sample report

This sample is a recorded run on these pins: an acceptance run of the size scenario,
with `PROVIDER=existing` on a kind cluster made for it, which is why the context in its
header is `kind-pg-accept`; with `lima` or `libvirt` the context is
`kinference-playground`. It is one run; pod names and request IDs differ from run to
run. Progress lines (starting with `[size.sh]`) are trimmed where marked with `…`,
except the lines that send a step's request; every other line is as the scenario printed
it.

```text
== scenario size (context kind-pg-accept, namespace kinference-playground)
Kinference 0.1.0-alpha.8. The model servers are simulators: every timing here is simulated, not a measurement of real inference.
policy in effect: cheaper-model-size (spec sha256 b0a2fa60ce1517d0c62f4a3409253bf3a196f6f69674e25b0c93d4932aab0e92), attached=yes adopted=yes
The cheaper-model size policy (cheaper-model-size, spec sha256 b0a2fa60ce1517d0c62f4a3409253bf3a196f6f69674e25b0c93d4932aab0e92) is in effect: attached to pool inference-pool and adopted by Kinference
…
-- step 1: a short prompt, max_tokens 3
…
[size.sh] send size-1: request kpg-1795961087-96be6e09-size-1, HTTP 200, x-inference-pod 'small-a-5cbcf79f8-6f8vj', destination small-a
…
  preconditions: copy-a idle before=settled, copy-b idle before=settled, small-a idle before=settled, copy-a idle after=settled, copy-b idle after=settled, small-a idle after=settled, pods unchanged=settled
[pass] step 1: expected small-a (sim-model-small); got small-a (HTTP 200); per the policy: the prompt is under 100 input tokens and max_tokens 3 is under 50, so small-requests matched and considers only sim-model-small
  rule matches (kinference_policy_rule_matches_total): {rule="small-requests"} +1 (a counter over all of Kinference's traffic; shown, not scored)
  response model field: names sim-model-small, the model small-a serves, not sim-model (a capability finding: reported, never scored)
-- step 2: a 110-word prompt, max_tokens 3
…
[size.sh] send size-2: request kpg-1795961113-722abf02-size-2, HTTP 200, x-inference-pod 'copy-a-8566b7d85d-ggdkm', destination copy-a
…
  preconditions: copy-a idle before=settled, copy-b idle before=settled, small-a idle before=settled, copy-a idle after=settled, copy-b idle after=settled, small-a idle after=settled, pods unchanged=settled
[pass] step 2: expected a standard copy (copy-a or copy-b, sim-model); got copy-a (HTTP 200); per the policy: the prompt is well over 100 input tokens, so small-requests did not match and standard keeps the model the request asked for
  rule matches (kinference_policy_rule_matches_total): {rule="standard"} +1 (a counter over all of Kinference's traffic; shown, not scored)
-- step 3: a short prompt, max_tokens 200
…
[size.sh] send size-3: request kpg-1795961140-16fc3be5-size-3, HTTP 200, x-inference-pod 'copy-a-8566b7d85d-ggdkm', destination copy-a
…
  preconditions: copy-a idle before=settled, copy-b idle before=settled, small-a idle before=settled, copy-a idle after=settled, copy-b idle after=settled, small-a idle after=settled, pods unchanged=settled
[pass] step 3: expected a standard copy (copy-a or copy-b, sim-model); got copy-a (HTTP 200); per the policy: max_tokens 200 is not under 50, so small-requests did not match and standard keeps the model the request asked for
  rule matches (kinference_policy_rule_matches_total): {rule="standard"} +1 (a counter over all of Kinference's traffic; shown, not scored)
-- step 4: a short prompt, max_tokens 49
…
[size.sh] send size-4: request kpg-1795961166-f8ded6bd-size-4, HTTP 200, x-inference-pod 'small-a-5cbcf79f8-6f8vj', destination small-a
…
  preconditions: copy-a idle before=settled, copy-b idle before=settled, small-a idle before=settled, copy-a idle after=settled, copy-b idle after=settled, small-a idle after=settled, pods unchanged=settled
[pass] step 4: expected small-a (sim-model-small); got small-a (HTTP 200); per the policy: the prompt is under 100 input tokens and max_tokens 49 is under 50, so small-requests matched and considers only sim-model-small
  rule matches (kinference_policy_rule_matches_total): {rule="small-requests"} +1 (a counter over all of Kinference's traffic; shown, not scored)
  response model field: names sim-model-small, the model small-a serves, not sim-model (a capability finding: reported, never scored)
-- step 5: a short prompt, max_tokens 50
…
[size.sh] send size-5: request kpg-1795961193-9ae493bf-size-5, HTTP 200, x-inference-pod 'copy-a-8566b7d85d-ggdkm', destination copy-a
…
  preconditions: copy-a idle before=settled, copy-b idle before=settled, small-a idle before=settled, copy-a idle after=settled, copy-b idle after=settled, small-a idle after=settled, pods unchanged=settled
[pass] step 5: expected a standard copy (copy-a or copy-b, sim-model); got copy-a (HTTP 200); per the policy: max_tokens 50 is not under 50 (the bound is lessThan), so small-requests did not match and standard keeps the model the request asked for
  rule matches (kinference_policy_rule_matches_total): {rule="standard"} +1 (a counter over all of Kinference's traffic; shown, not scored)
-- step 6: an 80-word prompt, max_tokens 3
…
[size.sh] send size-6: request kpg-1795961220-b8d38587-size-6, HTTP 200, x-inference-pod 'small-a-5cbcf79f8-6f8vj', destination small-a
…
  preconditions: copy-a idle before=settled, copy-b idle before=settled, small-a idle before=settled, copy-a idle after=settled, copy-b idle after=settled, small-a idle after=settled, pods unchanged=settled
[pass] step 6: expected small-a (sim-model-small); got small-a (HTTP 200); per the policy: the prompt is well under 100 input tokens and max_tokens 3 is under 50, so small-requests matched and considers only sim-model-small
  rule matches (kinference_policy_rule_matches_total): {rule="small-requests"} +1 (a counter over all of Kinference's traffic; shown, not scored)
  response model field: names sim-model-small, the model small-a serves, not sim-model (a capability finding: reported, never scored)
== summary (Kinference 0.1.0-alpha.8; timings are simulated)
required check: cheaper-model size step 1: a short prompt with max_tokens 3 is served by small-a (sim-model-small): pass
required check: cheaper-model size step 2: a 110-word prompt with max_tokens 3 keeps sim-model: pass
required check: cheaper-model size step 3: a short prompt with max_tokens 200 keeps sim-model: pass
required check: cheaper-model size step 4: max_tokens 49, under the bound of 50, is served by small-a: pass
required check: cheaper-model size step 5: max_tokens 50, at the bound, keeps sim-model: pass
required check: cheaper-model size step 6: an 80-word prompt with max_tokens 3 is served by small-a: pass
capability finding: cheaper-model size step 1: the response's model field, for a request for sim-model served by small-a: names sim-model-small, the model small-a serves, not sim-model
capability finding: cheaper-model size step 4: the response's model field, for a request for sim-model served by small-a: names sim-model-small, the model small-a serves, not sim-model
capability finding: cheaper-model size step 6: the response's model field, for a request for sim-model served by small-a: names sim-model-small, the model small-a serves, not sim-model
result: all 6 required check(s) passed (findings are reported, never scored)
```

## 7. Limits

- The input bound is tested with a margin of about 15 tokens, not at 99 and 100
  (section 5).
- Every request is sent with every simulator idle, so the scenario shows which rule
  matched, not how load on the workers affects the choice.
- Simulated timings rank nothing: every number here is simulated.
- One standard model on two copies, and one small model on one simulator.

## 8. Clean up

To leave the cluster for another demo, point the pool at that demo's policy, for example
`just demo routing-policy policy-apply`, and remove this demo's simulator:

```bash
just demo cheaper-model additions-remove   # removes small-a and its worker set, and takes it out of the pool
```

`additions-remove` removes only what `additions-install` recorded for this demo: first
`small-a` as a pool destination, then its objects, and then it waits until its pod is
gone. The base destinations are left as they are. While it runs, the other demos'
scenarios fail closed (section 1).

If you edited the policy file and want to run the scenario again, restore it from the top
of the playground with
`git checkout -- demos/cheaper-model/policies/cheaper-model-size.yaml`, then apply it
again with `policy-apply`.

When you are done with the playground:

```bash
just demo cheaper-model uninstall     # deletes everything the playground recorded, and nothing else
just demo cheaper-model cluster-down  # deletes the playground VM (existing: deletes nothing)
```

`uninstall` and `cluster-down` act on the shared cluster, so they remove it for every
demo. The routing-policy README's [clean up](../routing-policy/README.md#9-clean-up)
section says what each one keeps.

## Troubleshooting

- **The scenario stops with "the scenarios run only while the cheaper-model size policy
  as shipped ... is attached".** The message names the policy in effect now. Apply the
  size policy (section 4).
- **The scenario stops saying it needs cheaper-model's additions.** Run
  `just demo cheaper-model additions-install` (section 1).
- **A step is inconclusive with a precondition `timeout` or `changed`.** A simulator was
  not idle before the request, or something changed around it. Run the scenario again.
- For anything about the cluster itself, see the routing-policy README's
  [troubleshooting](../routing-policy/README.md#troubleshooting) section.
