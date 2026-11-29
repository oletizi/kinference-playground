# A smaller model for small requests, and a latency budget, with Kinference

> **This is a teaching demo, not a deployment blueprint.** It takes deliberate shortcuts
> to keep the mechanics legible, and the model servers are simulated. Do not run this
> configuration in a real environment. The shortcuts the playground shares are listed in
> the routing-policy demo's [PRODUCTION-NOTES.md](../routing-policy/PRODUCTION-NOTES.md);
> this demo adds none of its own.
>
> **Timings are simulated.** The model servers are simulators (llm-d-inference-sim), so
> nothing here is a performance figure. The latency budget is a configured bound on
> Kinference's simulated predictions: the budget scenario is a functional test, not a
> benchmark.

Kinference is an inference control plane for Kubernetes and vLLM. A platform team that
serves a standard model may want some requests answered by a smaller model instead:
small requests always, and others when the smaller model can still respond in time.
This demo shows two Kinference policies for that, one scenario each:

- **By size.** [`policies/cheaper-model-size.yaml`](policies/cheaper-model-size.yaml)
  sends small requests to the small model, and larger ones keep the model they asked for.
  The `size` scenario sends six requests on either side of the bounds.
- **By latency budget.** [`policies/cheaper-model-budget.yaml`](policies/cheaper-model-budget.yaml)
  considers both models, drops any candidate whose predicted time to first token is over
  a budget, serves the lowest prediction left, and refuses the request when nothing is
  left. The `budget` scenario loads the model servers and sends three requests.
  **The budget scenario is held back** (section 6).

**What this demo claims, and what it does not.** Throughout, "less expensive" is an
illustrative assumption: two simulator model names, one called small, establish neither
real cost nor equivalent answer quality. Request size is the chosen heuristic: it is not
evidence that a prompt is simple, or that the small model suits it. Matching on size
stands in for "simple prompts" until semantic classification ships. The budget policy
selects by predicted speed, not by cost: section 8 says what that leaves out.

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
table lists the rest. A different version may behave differently: the predictions, the
budget, the refusal text and the tokenize finding below were recorded on these pins.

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

## 2. Read the policies

```bash
just demo cheaper-model listing                                    # the size policy's rules (its spec.rules)
just demo cheaper-model listing policies/cheaper-model-budget.yaml  # the budget policy's rules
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
  is left out, and the scenarios compare the policy in the cluster with the file.

**`cheaper-model-budget`** has one rule, **`within-budget`**, for tenant `cheap-app`:

- **Consider** the local copies of both models, `sim-model` and `sim-model-small`.
- **Exclude** any candidate whose predicted time to first token is over 404 ms
  (`over-budget`, `predictedTTFT: {greaterThan: 404ms}`).
- **Select** the remaining candidate with the lowest predicted time to first token.
- **If nothing is left**, reject the request (`onEmpty: Reject`).

The budget must be written as a duration, `404ms`. With a bare number, `greaterThan: 404`,
`kinfctl check` reports an `InvalidTerm` on these pins: "a duration takes a string with
units (`5s`, `200ms`), not a bare number. An invalid term fails closed, so this exclusion
never drops anything." Such a policy would still be admitted to the cluster, and would
silently drop nothing. Section 3's check catches it.

Requests no rule matches are served locally (`unmatched: ServeLocal`) by both policies.
Each scenario is written for its policy as shipped, and its explanations describe these
rules. It checks the policy in effect against the shipped policy's spec (a fixed hash) and
refuses to run against any other policy, an edited copy of the file included. To
experiment, copy a file, change the copy, and check it with `policy-check`.

## 3. Check the policies

```bash
just demo cheaper-model policy-check                                    # the size policy
just demo cheaper-model policy-check policies/cheaper-model-budget.yaml  # the budget policy
```

`policy-check` runs `kinfctl check` twice and prints `kinfctl`'s own output: on the
policy alone, then against the pool installed in your cluster. Exit code `0` means
`kinfctl` found nothing to fix. The routing-policy README's
[check section](../routing-policy/README.md#6-check-the-policy) explains the other codes.

## 4. Apply a policy

```bash
just demo cheaper-model policy-apply                                    # the size policy, for the size scenario
just demo cheaper-model policy-apply policies/cheaper-model-budget.yaml  # the budget policy, for the budget scenario
```

`policy-apply` checks the file against the pool, applies it, points the pool's
`spec.policyRef` at it and waits until Kinference has adopted it. The pool carries one
policy at a time, so applying one replaces whichever policy was attached before: this
demo's other policy, or another demo's. Each scenario needs its own policy, so apply the
size policy before `run size` and the budget policy before `run budget`. `status` shows
which policy is in effect.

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
15 tokens either side of 100. Kinference's own count for a request is not observable, so
the scenario does not test 99 and 100, and the demo claims nothing about the exact
boundary.

Before each request the scenario waits until every simulator is idle on two reads a few
seconds apart (nothing waiting or running on it, and Kinference's queue reading for it at
0). Right after the request it reads them again and compares their pods with the pods it
read before. If anything changed around the request, the step is inconclusive.

## 6. Run the budget scenario

**The budget scenario is held back: it is not yet a reliable check.** Its refusal step
(step 2) must show that no model server received the refused request, and it reads each
server's log to do that. The model servers' logs rotate every few minutes, and on the
pinned stack a rotation usually falls inside the step, so the step usually ends
inconclusive and the scenario exits 1. In recorded runs on these pins, step 2 was
inconclusive in 4 of 7. Steps 1 and 3 passed every time, and the routing decisions and
predictions were as described below every time. An inconclusive step claims nothing
either way; it is never a pass. You can run the scenario to watch the decisions, but do
not expect every required check to pass until the refusal check is reworked.

```bash
just demo cheaper-model policy-apply policies/cheaper-model-budget.yaml
just demo cheaper-model run budget
```

The scenario waits until every simulator is idle, then runs three steps. Each is a
required check.

1. **`copy-a` and `copy-b` busy, `small-a` idle.** Both standard copies are predicted over
   the budget and dropped; `small-a` is the only candidate left and serves the request.
2. **Every worker busy.** Every candidate is predicted over the budget, so the request is
   refused with HTTP 403 naming the rule, and no worker receives it.
3. **`copy-b` released and idle again, `copy-a` and `small-a` still busy.** `copy-b` is
   the only candidate within the budget and serves the request.

These are the three decisions of a recorded run on these pins, in its order and with its
prompts ("budget check b1-standard-busy", "budget check b2-all-busy" and "budget check
b3-small-busy", `max_tokens` 3). In that run Kinference predicted, all simulated:

| Step | `copy-a` | `copy-b` | `small-a` | Outcome |
|---|---|---|---|---|
| 1 | 407.742 ms | 407.742 ms | 400 ms | `small-a` served |
| 2 | 407.742 ms | 407.742 ms | 406 ms | refused |
| 3 | 407.742 ms | 401.742 ms | 406 ms | `copy-b` served |

The budget is a configured bound on simulated predictions, so this scenario is a
functional test, not a benchmark. A held worker's prediction rose by about 6 ms over its
idle value. That separation comes from the load the scenario places on the workers, not
from any property of the models: all three run the same simulator settings.

The scenario keeps a worker busy with a replenishing hold. Six client loops send short
requests (30 words, `max_tokens` 30, not streamed) straight to the worker, not through
Kinference, and each loop sends the next as soon as the last completes. So the holds make
no routing decisions, and each step's window holds its one request. Busy means
Kinference's queue reading settled above 2 right before the request and is still there
right after it; idle means nothing at all on the worker. If anything changed around the
request, or the pods changed, the step is inconclusive.

## 7. How to read the report

Each step prints a line such as `[pass] step 1: expected ...; got ...`.

- **Where a request went** comes only from its own response, never from an expectation,
  a log or a counter. A served response names its pod in the `x-inference-pod` header,
  which the simulator sets itself. A refusal is a 403 whose body names the rule. In a
  recorded run on these pins, Kinference reported: "every candidate was excluded by rule `within-budget` (onEmpty: Reject)".
- **The predictions line** shows each candidate's predicted time to first token for that
  one decision. Kinference's `kinference_predicted_ttft_ms` histogram records every
  candidate it scores, per worker; the scenario reads it right before and right after the
  request, and each candidate's prediction is the change in its `_sum`. That holds only
  when the window held this one decision: `kinference_picks_total` rose by exactly 1 and
  each candidate's `_count` by exactly 1. A worker is matched by its current pod IP, since
  a restarted pod leaves its old series behind. When the window is not isolated, the step
  shows only its destination and Kinference's own prediction for the chosen candidate,
  and is inconclusive.
- **The invariant line** checks Kinference's decision against those predictions. A served
  request passes only when its worker was within the budget and the lowest within it, by
  more than the tie tolerance (0 ms, as Kinference reported it in a recorded run; a tie is
  reported as a tie). A refusal passes only when every candidate was over the budget.
  Success with every candidate over budget fails, and so does a refusal with a candidate
  within it.
- **The setup line** says whether the predictions put exactly the intended candidate (step
  2: none) within the budget. If not, the step did not test what it meant to and is
  inconclusive, even when the invariant holds.
- **"No worker receives it"** in step 2 rests on two things. The first is Kinference's
  refusal. The second is each worker's own log, checked by request ID: the rule considers
  only `copy-a`, `copy-b` and `small-a`, so they are every place the request could have
  gone. A loaded worker's log is large and rotates, so the scenario sends one marker
  request straight to each worker before the request and one after, and each log must
  hold its two markers in order. A missing marker makes the step inconclusive; the request
  ID in any worker's log fails it.
- **Kinference's observation event** is the decision's log event (`first token
  observed`). It carries the chosen candidate's prediction, shown next to the step and
  never scored. In a recorded run on these pins the refusal had none.
- `per the policy:` marks the policy's reading: why the policy should have sent the
  request there. In the report's step lines, `Kinference reported:` marks Kinference's
  own words, used only when it refused a request and named the rule. Kinference gives no
  reason for a 200.
- **Required checks** are `pass`, `fail` or `inconclusive`. `inconclusive` means the
  scenario could not establish that the conditions held, so it claims nothing either way.
  A failed or inconclusive step explains itself with `the policy intended:`, not `per the
  policy:`, because that is not what happened.
- **Capability findings** are reported and never scored: which model served each budget
  step (the small model won step 1 in a recorded run), and what the response's model field
  names for a request `small-a` served (it names `sim-model-small`, though the request
  asked for `sim-model`).
- **The rule matches and decision outcome lines** show how Kinference's
  `kinference_policy_rule_matches_total` and `kinference_policy_decisions_total` counters
  moved. They count all of Kinference's traffic, so they are shown and never scored.
- The exit code is `0` only when every required check passed, and `1` otherwise. A
  scenario that stops with an `[error]` line (another policy in effect, the additions
  missing, a port taken) also exits 1 and prints no summary.

## Sample report

This sample shows the shape of a passing budget report. It was produced by the
playground's test suite against stubbed responses, not by a cluster run, so the context
is the test suite's `ctx-a` and the pod names, IPs, request IDs, queue readings and
predictions are the stubs' (the predictions copy the recorded run's). On a cluster they
differ from run to run. Progress lines (starting with `[budget.sh]`) are trimmed where
marked with `…`.

```text
== scenario budget (context ctx-a, namespace kpg)
Kinference 0.1.0-alpha.8. The model servers are simulators: every timing here is simulated, not a measurement of real inference.
policy in effect: cheaper-model-budget (spec sha256 b9aad2a5dcf7e933bfda455e813b99201021feccac1e846340e0a9d3fe29dcf3), attached=yes adopted=yes
The cheaper-model budget policy (cheaper-model-budget, spec sha256 b9aad2a5dcf7e933bfda455e813b99201021feccac1e846340e0a9d3fe29dcf3) is in effect: attached to pool inference-pool and adopted by Kinference
…
-- start: every worker idle (copy-a idle=settled, copy-b idle=settled, small-a idle=settled)
-- step 1: copy-a and copy-b busy, small-a idle
[budget.sh] holding 6 replenishing request loops on copy-a (30-word requests, max_tokens 30, each re-sent as it completes; sent to its Service, not through the gateway)
[budget.sh] holding 6 replenishing request loops on copy-b (30-word requests, max_tokens 30, each re-sent as it completes; sent to its Service, not through the gateway)
…
[budget.sh] send budget-1: request kpg-1795576128-ab12cd34-budget-1, HTTP 200, x-inference-pod 'small-a-5ccd495b79-bt7ft', destination small-a
…
  preconditions: copy-a above 2 before=settled, copy-b above 2 before=settled, small-a idle before=settled, copy-a above 2 after=settled, copy-b above 2 after=settled, small-a idle after=settled, pods unchanged=settled
  predicted time to first token per candidate (kinference_predicted_ttft_ms, its _sum change over a window holding only this decision; simulated): copy-a 407.742 ms, copy-b 407.742 ms, small-a 400 ms (budget 404 ms)
  invariant (budget 404 ms, tie tolerance 0 ms): pass: small-a is the only candidate within budget
  setup: met: small-a alone within the 404 ms budget
  Kinference's observation event for kpg-1795576128-ab12cd34-budget-1: predicted_ms 400, workerset kpg/small-a (shown, not scored)
[pass] step 1: expected small-a, the only candidate within the 404 ms budget; got small-a (HTTP 200); per the policy: copy-a and copy-b were predicted over the 404 ms budget, so over-budget dropped them, and small-a was the only candidate left
  decision outcome (kinference_policy_decisions_total): {outcome="chosen"} +1 (a counter over all of Kinference's traffic, not a receipt for this request; shown, not scored)
-- step 2: every worker busy
[budget.sh] holding 6 replenishing request loops on small-a (30-word requests, max_tokens 30, each re-sent as it completes; sent to its Service, not through the gateway)
…
[budget.sh] send budget-2: request kpg-1795576128-ab12cd34-budget-2, HTTP 403, x-inference-pod '', destination none, rule within-budget
…
  preconditions: copy-a above 2 before=settled, copy-b above 2 before=settled, small-a above 2 before=settled, copy-a above 2 after=settled, copy-b above 2 after=settled, small-a above 2 after=settled, pods unchanged=settled
…
  copy-a log for kpg-1795576128-ab12cd34-budget-2, between markers kpg-mark-0123456789abcdef0123456789abcdef-before-budget-2-copy-a and kpg-mark-0123456789abcdef0123456789abcdef-after-budget-2-copy-a: absent
…
  copy-b log for kpg-1795576128-ab12cd34-budget-2, between markers kpg-mark-0123456789abcdef0123456789abcdef-before-budget-2-copy-b and kpg-mark-0123456789abcdef0123456789abcdef-after-budget-2-copy-b: absent
…
  small-a log for kpg-1795576128-ab12cd34-budget-2, between markers kpg-mark-0123456789abcdef0123456789abcdef-before-budget-2-small-a and kpg-mark-0123456789abcdef0123456789abcdef-after-budget-2-small-a: absent
  (absent: the worker received nothing; uncovered: its log does not hold both markers in order, so it cannot show that)
  predicted time to first token per candidate (kinference_predicted_ttft_ms, its _sum change over a window holding only this decision; simulated): copy-a 407.742 ms, copy-b 407.742 ms, small-a 406 ms (budget 404 ms)
  invariant (budget 404 ms, tie tolerance 0 ms): pass: every candidate was over the 404 ms budget
  setup: met: every candidate over the 404 ms budget
  Kinference's observation event for kpg-1795576128-ab12cd34-budget-2: none found (shown, not scored)
[pass] step 2: expected refused (HTTP 403) by rule within-budget, sent to no worker; got none (HTTP 403, rule within-budget); Kinference reported: every candidate was excluded by rule `within-budget` (per the policy: every candidate was predicted over the 404 ms budget, so over-budget dropped them all, and onEmpty is Reject)
  decision outcome (kinference_policy_decisions_total): {outcome="rejected_on_empty"} +1 (a counter over all of Kinference's traffic, not a receipt for this request; shown, not scored)
-- step 3: copy-b released and idle again, copy-a and small-a busy
…
[budget.sh] send budget-3: request kpg-1795576128-ab12cd34-budget-3, HTTP 200, x-inference-pod 'copy-b-8467758b48-m8wbw', destination copy-b
…
  preconditions: copy-a above 2 before=settled, copy-b idle before=settled, small-a above 2 before=settled, copy-a above 2 after=settled, copy-b idle after=settled, small-a above 2 after=settled, pods unchanged=settled
  predicted time to first token per candidate (kinference_predicted_ttft_ms, its _sum change over a window holding only this decision; simulated): copy-a 407.742 ms, copy-b 401.742 ms, small-a 406 ms (budget 404 ms)
  invariant (budget 404 ms, tie tolerance 0 ms): pass: copy-b is the only candidate within budget
  setup: met: copy-b alone within the 404 ms budget
  Kinference's observation event for kpg-1795576128-ab12cd34-budget-3: predicted_ms 401.742, workerset kpg/copy-b (shown, not scored)
[pass] step 3: expected copy-b, the only candidate within the 404 ms budget; got copy-b (HTTP 200); per the policy: copy-a and small-a were predicted over the 404 ms budget, so over-budget dropped them, and copy-b was the only candidate left
  decision outcome (kinference_policy_decisions_total): {outcome="chosen"} +1 (a counter over all of Kinference's traffic, not a receipt for this request; shown, not scored)
  Only single-survivor decisions are shown: the drop and the refusal are checked, choosing between two candidates within budget is not. The rule selects by predicted speed, not by cost.
…
== summary (Kinference 0.1.0-alpha.8; timings are simulated)
required check: cheaper-model budget step 1: both standard copies busy, small-a idle: small-a, the only candidate within budget, serves the request: pass
required check: cheaper-model budget step 2: every candidate busy and over budget: the request is refused naming the rule, and no worker receives it: pass
required check: cheaper-model budget step 3: copy-b idle again, copy-a and small-a busy: copy-b, the only candidate within budget, serves the request: pass
capability finding: cheaper-model budget step 1: which model served: the small model, sim-model-small (small-a)
capability finding: cheaper-model budget step 3: which model served: the standard model, sim-model (copy-b)
result: all 3 required check(s) passed (findings are reported, never scored)
```

## 8. Limits

- Only single-survivor decisions are shown: in steps 1 and 3 one candidate was within
  the budget, in step 2 none. So the drop on `predictedTTFT` and `onEmpty: Reject` are
  checked, and choosing between two candidates within the budget is not demonstrated.
- The budget policy selects by predicted speed, not by cost. "A less expensive model when
  it can still respond in time" is shown only where the small model is the sole
  candidate within the budget (step 1).
- Kinference reported: "tokenize failed; picking on load alone", for `small-a`, in a
  recorded run on these pins. It asked `small-a` to count the prompt under the requested
  model's name, `sim-model`, which `small-a` does not serve. So `small-a`'s predictions
  are made from load alone, without the prompt, while the standard copies' include the
  prompt's prefill. The comparison between the two models is not prompt-aware. With every
  worker idle, `small-a` would be predicted lowest only because its prompt is not priced
  (an inference from the recorded idle values; no such decision was sent), which is why
  no all-idle step is run.
- The budget, 404 ms, is tuned to this stack: in a recorded run it sat about 2 to 3 ms
  from the nearest predictions either side (simulated). It must be re-derived if the
  prompts or the simulator settings change, and on another release.
- The size scenario's input bound is tested with a margin of about 15 tokens, not at 99
  and 100 (section 5).
- The load goes straight to the workers' Services, not through the gateway. That keeps
  each step's routing decision to its one request.
- Predictions from separate requests are not a comparison of the models, and the
  simulator settings rank nothing: every number here is simulated.
- One standard model on two copies, one small model on one simulator, one budget.

## 9. Clean up

To leave the cluster for another demo, point the pool at that demo's policy, for example
`just demo routing-policy policy-apply`, and remove this demo's simulator:

```bash
just demo cheaper-model additions-remove   # removes small-a and its worker set, and takes it out of the pool
```

`additions-remove` removes only what `additions-install` recorded for this demo: first
`small-a` as a pool destination, then its objects, and then it waits until its pod is
gone. The base destinations are left as they are. While it runs, the other demos'
scenarios fail closed (section 1).

If you edited a policy file and want to run its scenario again, restore it from the top
of the playground, for example with
`git checkout -- demos/cheaper-model/policies/cheaper-model-budget.yaml`, then apply it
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
  as shipped ... is attached"** (or the budget policy). The message names the policy in
  effect now. Apply the scenario's own policy (section 4).
- **The scenario stops saying it needs cheaper-model's additions.** Run
  `just demo cheaper-model additions-install` (section 1).
- **A budget step is inconclusive with a precondition `timeout`.** A hold did not push
  Kinference's queue reading above 2 on a worker in time, or a released worker did not
  drain to idle. Run the scenario again.
- **A budget step is inconclusive with "not isolated" or "setup: not met".** Another
  decision fell in the window, or the predictions did not put the candidates either side
  of the budget as the step needs. On a stack other than the pinned one the budget may
  need re-deriving (section 8).
- **Step 2 is inconclusive with a worker log `uncovered`.** That worker's log did not hold
  both markers in order, usually because it rotated during the step. The budget scenario
  is held back for this reason (section 6): the model servers' logs rotate every few
  minutes, so running it again often ends the same way. The refusal itself (HTTP 403 naming
  `within-budget`) and the predictions are still shown.
- For anything about the cluster itself, see the routing-policy README's
  [troubleshooting](../routing-policy/README.md#troubleshooting) section.
