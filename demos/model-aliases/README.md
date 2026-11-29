# Model aliases with Kinference

> **This is a teaching demo, not a deployment blueprint.** It takes deliberate shortcuts
> to keep the mechanics legible, and the model servers are simulated. Do not run this
> configuration in a real environment. The shortcuts the playground shares are listed in
> the routing-policy demo's [PRODUCTION-NOTES.md](../routing-policy/PRODUCTION-NOTES.md);
> this demo adds none of its own.
>
> **Timings are simulated.** The model servers are simulators (llm-d-inference-sim), so
> nothing here is a performance figure.

Kinference is an inference control plane for Kubernetes and vLLM. A platform team often
wants clients to ask for a stable name, such as `chat`, while the model behind that name
changes. Kinference supports this with aliases: a worker set declares the model it
serves and, next to it, other names it answers to (`spec.models[].aliases`). Two worker
sets may declare the same alias.

This demo shows how a request by name finds its worker set when no policy is attached.
It adds two simulated model servers to the playground cluster and runs one scenario
with four requests, each with a different model name:

| Simulator | Serves (`--model`) | Worker set | Declared in `spec.models` |
|---|---|---|---|
| `alias-x` | `sim-alias-x` | `alias-x` | `{name: sim-alias-x, aliases: [chat, chat-shared]}` |
| `alias-y` | `sim-alias-y` | `alias-y` | `{name: sim-alias-y, aliases: [chat-shared]}` |

- `chat` is declared only by `alias-x`;
- `sim-alias-x` is `alias-x`'s own (upstream) name;
- `chat-shared` is declared by both;
- `no-such-model` is declared by neither.

Each simulator answers only its own model name. A request that reached one under an
alias, unchanged, would be refused by the simulator itself.

All commands below run from the repository root with `just demo model-aliases <target>`.
To list the targets: `just demo model-aliases default`.

## Pinned versions

The demo uses the playground's pins in [`base/pins.env`](../../base/pins.env): Kinference
0.1.0-alpha.8 (charts, image and `kinfctl`) and llm-d-inference-sim v1.2.0, pinned by
digest. The routing-policy README's [pinned versions](../routing-policy/README.md#pinned-versions)
table lists the rest. A different version may behave differently: the 503 text and the
shared alias's behavior below were recorded on these pins.

## 1. Set up the cluster

If you already have a playground cluster from another demo, skip the first block: this
demo uses the same install.

Otherwise, the steps are the same for every demo. The routing-policy README explains
each one in detail, including which `PROVIDER` to choose
([prerequisites](../routing-policy/README.md#1-prerequisites) and
[configuration](../routing-policy/README.md#2-configure)).

```bash
just demo model-aliases config        # creates config.local.env at the top from the example, then prints it
just demo model-aliases prereqs       # checks tools, installs kinfctl to .state/bin
just demo model-aliases cluster-up    # creates (or reuses) the cluster for your PROVIDER
just demo model-aliases install       # installs the gateway, Kinference, the copies and the provider stand-in
```

Then add this demo's two simulators to the shared cluster:

```bash
just demo model-aliases additions-install   # adds alias-x and alias-y, their worker sets, and both as pool destinations
just demo model-aliases status              # what is installed, readiness, which policy is in effect
```

`additions-install` applies the manifests in [`additions/`](additions/), records each
object it creates under this demo's name, appends the two worker sets to the pool's
destinations without touching the existing ones, and waits until both worker sets are
ready and the pool has resolved them. It refuses, changing nothing, if an object of the
same name already exists and the playground did not create it for this demo. Running it
again changes nothing.

**While the alias simulators roll out or are removed, the other demos' scenarios stop
with an error instead of running.** Every scenario port-forwards every playground
simulator, and a simulator that is still starting or is going away cannot be forwarded,
so a routing-policy or provider-burst scenario started at that moment fails closed. Run
it again once `additions-install` or `additions-remove` has finished.

## 2. Detach any policy

Aliases resolve with no policy attached. The InferencePool's `spec.policyRef`, when
unset, means basic model routing: every worker set serving the model in the request,
aliases included, is considered, and the one with the lowest expected time to first
token is chosen. The scenario is written for that case and refuses to run while the
pool has a policy attached, for example the routing-policy demo's example policy or the
provider-burst policy. It names the policy and stops; it never detaches another demo's
policy itself.

To detach it:

```bash
just demo model-aliases policy-detach
```

`policy-detach` removes the pool's `spec.policyRef`, records what it removed in
`.state/detached-policy`, and waits until Kinference reports the pool accepted at its
new generation, so the scenario can start right after it. The policy object stays in
the cluster. If no policy is
attached, it says so on an `[error]` line, changes nothing and exits 1; you can then
go straight to the scenario. To attach a policy again later, run its
demo's `policy-apply`, for example `just demo routing-policy policy-apply`.

## 3. Run the scenario

```bash
just demo model-aliases run
```

The scenario port-forwards to the gateway, the simulators, the provider stand-in and
Kinference's admin port (all on `127.0.0.1`). It prints what each worker set's status
reports about its models (`status.models[].aliases`), then sends four requests through
the gateway as tenant `alias-app`. Each is a required check.

1. **A request by the alias `chat`** is served by `alias-x`, the only worker set that
   declares it.
2. **A request by the upstream name `sim-alias-x`** is served by `alias-x`: declaring
   aliases does not hide a worker set's own model name.
3. **A request by the shared alias `chat-shared`** is served by `alias-x` or `alias-y`.
   Either passes. The step claims nothing about how such requests split (section 4).
4. **A request for `no-such-model`** gets Kinference's HTTP 503:
   ``no workers serve model `no-such-model` ``.

Before each request the scenario waits until both alias simulators are idle on two
reads a few seconds apart (nothing waiting or running on the simulator, and
Kinference's queue reading for it at 0). Right after the request it reads both again
and compares their pods with the pods it read before. If anything changed around the
request, the step is inconclusive.

## 4. How to read the report

Each step prints a line such as `[pass] step 1: expected alias-x; got alias-x ...`.

- **Where a request went** comes only from its own response, never from an expectation
  or a counter. A served response names its pod in the `x-inference-pod` header, which
  the simulator sets itself. Kinference's 503 names no pod.
- `per the policy:` marks the playground's reading of why the request should have gone
  there. With no policy attached, that reading is basic model routing.
  `Kinference reported:` marks Kinference's own words. On this stack that is its 503
  body for `no-such-model`, quoted verbatim, and the worker sets' `status.models` lines.
  Kinference gives no reason for a 200.
- **The 503.** On the pinned stack the answer was `HTTP/1.1 503 Service Unavailable`
  with a plain-text body of 38 bytes, not an OpenAI-style error object. Kinference
  reported: ``no workers serve model `no-such-model` ``. Step 4 passes only on that
  text. A 503 with any other body is inconclusive, because it does not show that
  Kinference was the one that answered.
- **The response's `model` field is a capability finding.** For steps 1 and 3 the
  report says what the response's `model` field names. On the pinned stack it named the
  upstream model (`sim-alias-x` for `chat`), not the alias the client sent, so a client
  cannot tell from the response which alias matched. The finding is reported and never
  scored: the step passes or fails on where the request went.
- **The shared alias's split is not load spreading.** Step 3 passes on either declaring
  worker set, and one request says nothing about how requests split. In a recorded run
  on these pins, at idle, every `chat-shared` request went to `alias-y`. For the first
  of them Kinference reported: "tokenize failed; picking on load alone", for worker set
  `alias-y`. Kinference had resolved `chat-shared` to `sim-alias-x` for the pick and
  asked `alias-y` to tokenize the prompt under that name, which `alias-y` does not
  serve. So `alias-y` was predicted without its prompt, came out ahead, and won. That is
  not a judgment that `alias-y` is faster, and it is not a share of the load. Whether a
  vLLM worker set behaves the same way was not tested.
- **Required checks** are `pass`, `fail` or `inconclusive`. `inconclusive` means the
  scenario could not establish that the conditions held (a simulator was not idle, the
  pods changed, a destination could not be read), so it claims nothing either way. A
  failed or inconclusive step explains itself with `the policy intended:`, not
  `per the policy:`, because that is not what happened.
- The exit code is `0` only when every required check passed, and `1` otherwise.
  Findings and observations never change it. A scenario that stops with an `[error]`
  line (a policy attached, the additions missing, a port taken) also exits 1 and prints
  no summary.

## Sample report

This sample is a recorded run on these pins: an acceptance run of this demo, with
`PROVIDER=existing` on a kind cluster made for it, which is why the context in its
header is `kind-pg-accept`; with `lima` or `libvirt` the context is
`kinference-playground`. It is one run; pod names and request IDs differ from run to
run. Progress lines (starting with `[model-aliases.sh]`) are trimmed where marked with
`…`, except the lines that send a step's request; every other line is as the scenario
printed it.

```text
== scenario model-aliases (context kind-pg-accept, namespace kinference-playground)
Kinference 0.1.0-alpha.8. The model servers are simulators: every timing here is simulated, not a measurement of real inference.
policy in effect: none (pool inference-pool has no spec.policyRef)
…
worker set alias-x: Kinference reported: status.models upstream sim-alias-x, aliases chat, chat-shared
worker set alias-y: Kinference reported: status.models upstream sim-alias-y, aliases chat-shared
-- step 1: a request by the alias chat
…
[model-aliases.sh] send step-1: request kpg-1795959734-4ced5d2c-step-1, HTTP 200, x-inference-pod 'alias-x-6b5f7bbff4-hl4dm', destination alias-x
…
  preconditions: alias-x idle before=settled, alias-y idle before=settled, alias-x idle after=settled, alias-y idle after=settled, alias pods unchanged=settled
[pass] step 1: expected alias-x; got alias-x (HTTP 200); per the policy: no policy is attached, so Kinference does basic model routing: it considers every worker set that serves the model asked for, by its upstream name or an alias; only alias-x declares chat
  response model field: names the upstream model sim-alias-x, not the alias chat (a capability finding: reported, never scored)
-- step 2: a request by the upstream name sim-alias-x
…
[model-aliases.sh] send step-2: request kpg-1795959752-8bb25bd5-step-2, HTTP 200, x-inference-pod 'alias-x-6b5f7bbff4-hl4dm', destination alias-x
…
  preconditions: alias-x idle before=settled, alias-y idle before=settled, alias-x idle after=settled, alias-y idle after=settled, alias pods unchanged=settled
[pass] step 2: expected alias-x; got alias-x (HTTP 200); per the policy: no policy is attached, so Kinference does basic model routing: it considers every worker set that serves the model asked for, by its upstream name or an alias; only alias-x serves sim-alias-x, and its aliases do not hide that name
-- step 3: a request by the shared alias chat-shared
…
[model-aliases.sh] send step-3: request kpg-1795959770-e7082e91-step-3, HTTP 200, x-inference-pod 'alias-y-7d7c7c5d7f-x2kz5', destination alias-y
…
  preconditions: alias-x idle before=settled, alias-y idle before=settled, alias-x idle after=settled, alias-y idle after=settled, alias pods unchanged=settled
[pass] step 3: expected alias-x or alias-y (both declare chat-shared); got alias-y (HTTP 200); per the policy: no policy is attached, so Kinference does basic model routing: it considers every worker set that serves the model asked for, by its upstream name or an alias; alias-x and alias-y both declare chat-shared, so either may serve it
  response model field: names the upstream model sim-alias-y, not the alias chat-shared (a capability finding: reported, never scored)
-- step 4: a request for a model no worker set serves
…
[model-aliases.sh] send step-4: request kpg-1795959788-c864641a-step-4, HTTP 503, x-inference-pod '', destination none
…
  preconditions: alias-x idle before=settled, alias-y idle before=settled, alias-x idle after=settled, alias-y idle after=settled, alias pods unchanged=settled
[pass] step 4: expected HTTP 503 with Kinference's no-workers text; got none (HTTP 503); Kinference reported: no workers serve model `no-such-model` (per the policy: no worker set declares no-such-model as its model or an alias, so there is nothing to route it to)
== summary (Kinference 0.1.0-alpha.8; timings are simulated)
required check: model-aliases step 1: a request by the alias chat is served by alias-x, the worker set that declares it: pass
required check: model-aliases step 2: a request by the upstream name sim-alias-x is served by alias-x: pass
required check: model-aliases step 3: a request by the shared alias chat-shared is served by a worker set that declares it (alias-x or alias-y): pass
required check: model-aliases step 4: a request for no-such-model, which no worker set serves, gets Kinference's 503: pass
capability finding: model-aliases step 1: the response's model field, for a request by the alias chat: names the upstream model sim-alias-x, not the alias chat
capability finding: model-aliases step 3: the response's model field, for a request by the alias chat-shared: names the upstream model sim-alias-y, not the alias chat-shared
observation (not scored): model-aliases step 3: which declaring worker set served chat-shared: alias-y; either passes, and one request says nothing about how requests split
result: all 4 required check(s) passed (findings are reported, never scored)
```

## 5. Clean up

To take this demo's simulators out of the shared cluster:

```bash
just demo model-aliases additions-remove    # removes only what additions-install recorded
```

`additions-remove` first takes `alias-x` and `alias-y` out of the pool's destinations
(checking each entry before removing it), then deletes the objects it recorded, newest
first, and waits until their pods are gone. Run with nothing recorded, it changes
nothing. While it runs, the other demos' scenarios fail closed, as in section 1.

To go back to another demo, attach its policy again, for example
`just demo routing-policy policy-apply`.

When you are done with the playground:

```bash
just demo model-aliases uninstall     # deletes everything the playground recorded, and nothing else
just demo model-aliases cluster-down  # deletes the playground VM (existing: deletes nothing)
```

`uninstall` and `cluster-down` act on the shared cluster, so they remove it for every
demo. The routing-policy README's [clean up](../routing-policy/README.md#9-clean-up)
section says what each one keeps.

## Troubleshooting

- **The scenario stops with "the model-aliases scenarios run only while no policy is
  attached".** The message names the policy in effect now. Detach it as in section 2.
- **The scenario stops with "this scenario needs model-aliases's additions".** The
  message lists what is missing. Run `just demo model-aliases additions-install`.
- **A step is inconclusive with a precondition `timeout` or `changed`.** An alias
  simulator was not idle, or its pods changed around the request. Check that no other
  scenario is running against the cluster, then run the scenario again.
- **Another demo's scenario stops while forwarding `alias-x` or `alias-y`.** This demo's
  additions were being installed or removed. Run it again once that has finished.
- For anything about the cluster itself, see the routing-policy README's
  [troubleshooting](../routing-policy/README.md#troubleshooting) section.
