# Routing policy with Kinference

> **This is a teaching demo, not a deployment blueprint.** It takes deliberate shortcuts
> to keep the mechanics legible, and the model servers are simulated. Do not run this
> configuration in a real environment. [PRODUCTION-NOTES.md](PRODUCTION-NOTES.md) lists
> each shortcut and what a real deployment does instead.
>
> **Timings are simulated.** The model servers are simulators (llm-d-inference-sim), so
> nothing here is a performance figure.

Kinference is an inference control plane for Kubernetes and vLLM. A platform owner
writes an `InferencePolicy` that says how requests are handled: which tenant's requests
may go where, which model servers to skip when they are busy, what to do when nothing is
left. This demo gives you one working example you can read, edit, check and exercise:

- a Kubernetes cluster (a VM on your machine, or a cluster you provide) with simulated
  model servers, Kinference, and a stand-in for an external model provider;
- the example policy, [`policies/listing-1.yaml`](policies/listing-1.yaml);
- `kinfctl`, Kinference's own policy checker, run before the policy is applied;
- three canned scenarios that send test load and print what the policy did.

It is the companion to an article about Kinference routing policy. You do not need the
article to use it. The article prints the example policy as its Listing 1, and this
README calls it Listing 1 too; the article explains what it is for.

All commands below run from the repository root with `just demo routing-policy <target>`.
To list the targets: `just demo routing-policy default`. Policy file arguments (for
`policy-check`, `policy-apply` and `listing`) are relative to `demos/routing-policy/`,
because that is where the demo's Justfile runs: write `policies/my-policy.yaml`, not
`demos/routing-policy/policies/my-policy.yaml`.

## Pinned versions

The playground was verified with these versions. They are pinned in
[`pins.env`](pins.env), and a different version may behave differently.

| Component | Version |
|-----------|---------|
| Kinference (charts, image, kinfctl) | 0.1.0-alpha.8 |
| Gateway chart (gateway, gateway-crds) | 0.1.0-alpha.7 |
| Gateway API | 1.5.1 (standard install) |
| kinfctl | 0.1.0-alpha.8 (downloaded and checked against a pinned sha256) |
| Simulator image | llm-d-inference-sim v1.2.0, pinned by digest |
| k3s (lima and libvirt) | v1.37.2+k3s1 |
| VM image (lima and libvirt) | Ubuntu 24.04 LTS server cloud image, release 20261017 |

## 1. Prerequisites

Pick one way to get a cluster. `PROVIDER` in your config says which.

| `PROVIDER` | Where it runs | You need |
|------------|---------------|----------|
| `lima` | a VM on a macOS arm64 laptop | [Lima](https://lima-vm.io/) (`limactl`) |
| `libvirt` | a VM on Linux (amd64 or arm64) with libvirt on this machine, or on a remote libvirt host over SSH, which also works from macOS | locally: `virsh`, `virt-install`, `qemu-img`, `cloud-localds` and `/dev/kvm`; for a remote host: a local `ssh`, with those tools and `/dev/kvm` on the host |
| `existing` | a cluster you already have | a dedicated, disposable cluster |

For every provider you also need `just`, `kubectl`, `helm` 4, `jq` and `curl`. Every
run of the playground on a cluster used Helm 4. `prereqs` also accepts Helm 3, and the
code handles its differences, but only the playground's stub tests have exercised that;
it has not been run on a cluster. `python3` and `bats` are needed only to run the playground's own test suite
(`just test`). `just demo routing-policy prereqs` checks the tools for your provider.

`kinfctl` is downloaded by `prereqs` into `.state/bin`, from a pinned Kinference release
and checked against a pinned sha256. Releases exist only for darwin-arm64, linux-amd64
and linux-arm64, so Intel Macs are not supported.

**Host resources (lima and libvirt).** The example config sizes the VM at 2 CPUs
(`VM_CPUS=2`), 4 GiB of memory (`VM_MEMORY=4GiB`) and a 20 GiB disk (`VM_DISK=20GiB`).
The machine that runs the VM needs that much free memory and disk in addition to what
it already uses. In two runs of every scenario that the maintainers measured (one with
libvirt at 4 CPUs and 8 GiB; one with Lima at these sizes, sampled from partway through
`cluster-up`), the guest's memory in use peaked at 1159 MiB, not counting up to 1468 MiB
of buffers and page cache, and its disk use at 2.8 GiB. You can lower or raise the
`VM_*` values in `config.local.env`; sizes below these defaults were not tested.

**libvirt.** The machine that runs libvirt (this one, or the remote host) needs an
`osinfo-db` new enough for `--os-variant ubuntu24.04`. Check it there with
`virt-install --osinfo list | grep -w ubuntu24.04`, which prints a line naming it when it
is known. `--osinfo list` needs virt-install 4.0 or later; with an older one, use
`osinfo-query os | grep -w ubuntu24.04` (from libosinfo's tools) instead.

**libvirt on a remote host.** Set `LIBVIRT_HOST=user@host` with key-based SSH login. The
tools and `/dev/kvm` must be on that host.

**existing.** The cluster must be dedicated to this demo and disposable, with no other
Kinference, gateway or Gateway API installation. `install` checks first, lists every
conflict it finds and stops without changing anything. It never adopts or deletes
anything it did not record. A cluster started with k3s v1.37 must be started with
`--disable=gateway-api-crd`: k3s bundles Gateway API CRDs, and preflight reports them
as conflicts otherwise.

## 2. Configure

```bash
just demo routing-policy config        # creates config.local.env from the example, then prints it
```

Edit `demos/routing-policy/config.local.env`. It is git-ignored, and it is the only
source of values: environment variables with the same names are ignored. The file is
sourced as shell, so quote values that contain spaces. A setting your provider uses
must not be left as `CHANGE_ME`. In the example file that is only `KUBE_CONTEXT`, which
only `existing` uses: with `lima` or `libvirt`, leave it as it is.

- `PROVIDER`: `lima`, `libvirt` or `existing`. With `existing`, set `KUBE_CONTEXT` to the
  context of the dedicated cluster (`kubectl config get-contexts` lists yours).
- `VM_NAME`, `VM_CPUS`, `VM_MEMORY`, `VM_DISK`: the VM for lima and libvirt. `VM_MEMORY`
  and `VM_DISK` are written `<n>GiB`, for example `4GiB`. `VM_NAME` is a hostname label:
  lowercase letters, digits and `-`.
- `LIBVIRT_HOST`: empty for libvirt on this machine, or `user@host`.
- `GATEWAY_LOCAL_PORT`: the local port the scenarios forward the gateway to (default 8080).
- `NAMESPACE`: the namespace the demo installs into, up to 54 characters. A second
  namespace, `<NAMESPACE>-provider`, holds the provider stand-in. Neither may exist
  before the first `install`.

```bash
just demo routing-policy prereqs       # checks tools, installs kinfctl to .state/bin
```

## 3. Create the cluster

```bash
just demo routing-policy cluster-up
```

For `lima` and `libvirt` this creates (or reuses) a VM running k3s at the pinned version,
without Traefik or the service load balancer. The kubeconfig is written only to
`demos/routing-policy/.state/kubeconfig`, with the context `kinference-playground`; your
`~/.kube/config` is not touched. From the repository root:

```bash
KUBECONFIG=demos/routing-policy/.state/kubeconfig kubectl --context kinference-playground get nodes
```

- **lima** forwards only the Kubernetes API server, to a free local port from 16443 up.
- **libvirt** on a remote host cannot be reached from your machine directly, so
  `cluster-up` opens an SSH port-forward from `127.0.0.1:<port>` to the VM's port 6443.
  It runs in the background; its port is in `.state/api-port`. Run `cluster-up` again
  to restore it (after a reboot, for example). `cluster-down` closes it. The VM's disk
  and cloud-init volumes are named `<VM_NAME>.qcow2` and `<VM_NAME>-seed.iso`; if
  volumes with those names exist that this checkout did not create, `cluster-up` stops and
  leaves them alone.
- **existing** creates nothing: it uses the context `KUBE_CONTEXT`.

The VM is marked as the playground's. If a VM named `VM_NAME` exists without that
marker, `cluster-up` and `cluster-down` stop and leave it alone; choose another
`VM_NAME`. Running `cluster-up` on the playground's own running VM reuses it.
The marker names the playground, not your checkout: use one checkout per `VM_NAME`.
Two clones with the same `VM_NAME` on one machine or libvirt host each take the
other's VM for their own, and `cluster-down` in either deletes it.

## 4. Install

```bash
just demo routing-policy install
```

`install` first checks that nothing it would create already exists, then installs, in
order: the Gateway API CRDs (checked against a pinned sha256), the gateway and Kinference
Helm charts, a gateway Service that stays inside the cluster, two simulated local model
servers (`copy-a` and `copy-b`), the provider stand-in (a third simulator that plays an
external provider, in `<NAMESPACE>-provider`), and the Kinference pool that groups them.
It waits until each is ready and records every object it creates, so `uninstall`
deletes exactly those. Running it again changes nothing.

```bash
just demo routing-policy status        # what is installed, readiness, which policy is in effect
```

## 5. Read and edit the policy

`policies/listing-1.yaml` is the example policy. In words: requests from the `research`
tenant (the `x-tenant` header, which the client sets; it is not authentication) are
served only by the local simulator copies, never the provider stand-in. A copy with more
than two queued prompts is dropped; of those left, the one with the lowest predicted time
to first token is chosen; if none is left, the request is rejected rather than sent
elsewhere. Requests no rule matches are served locally too.

```bash
just demo routing-policy listing       # the policy's rules, as the article prints them
```

To experiment, copy the file and change the copy: the queue limit, the tenant,
`onEmpty`. Then check and apply the copy (the next two sections), for example:

```bash
cp demos/routing-policy/policies/listing-1.yaml demos/routing-policy/policies/my-policy.yaml
just demo routing-policy policy-check policies/my-policy.yaml
```

Leave
`policies/listing-1.yaml` as shipped.

The scenarios in section 8 are written for Listing 1 as shipped, and their explanations
describe its rules. They check the policy in effect against Listing 1's shipped spec
(a fixed hash, not whatever the file holds now) and refuse to run against any other
policy, an edited `listing-1.yaml` included: they name the policy in effect and stop
without sending anything. To run them after experimenting, restore Listing 1 from the
top of the playground with
`git checkout -- demos/routing-policy/policies/listing-1.yaml` (needed only if you edited
it) and `just demo routing-policy policy-apply`.

## 6. Check the policy

```bash
just demo routing-policy policy-check
```

`policy-check` runs `kinfctl check` twice and prints `kinfctl`'s own output: on the
policy alone, then against the pool installed in your cluster. The second half needs
`install` first, because `kinfctl` reads the pool's destinations from the cluster.
Without an installed demo the second half prints an `[error]` line and `policy-check`
exits 3, whatever the first half found. It also fails if `kinfctl` did not
actually check an `InferencePolicy` from the file.

Exit codes (the highest of the two checks):

| Code | Meaning |
|------|---------|
| `0` | `kinfctl` found nothing to fix. |
| `1` | `kinfctl` reported findings (`E` error or `W` warning lines): the policy is rejected. |
| `2` | `kinfctl` could not check the input at all, for example a file with no `InferencePolicy`. This is not a verdict on a policy. |
| `3` | The playground's own error, on an `[error]` line: a missing file or `kinfctl`, a pool it could not read (run `install` first), a file `kubectl` cannot read, or `kinfctl` passing without having checked the file's `InferencePolicy`. |

### Break it on purpose

`policies/mistakes/` holds two deliberately wrong policies. Each says what is wrong in
its first lines. Check them:

```bash
just demo routing-policy policy-check policies/mistakes/missing-local-backend.yaml
just demo routing-policy policy-check policies/mistakes/unknown-model.yaml
```

- `missing-local-backend.yaml`: the `avoid-busy-replicas` exclusion has no
  `backend: { type: Local }`. `queuedPrompts` exists only for local copies, so `kinfctl`
  reports an error (`E`, `DropTermWrongClass`).
- `unknown-model.yaml`: the `consider` entry names a model no destination serves.
  `kinfctl` can see this only against the pool, so it is flagged only by the second half
  of `policy-check`, as a warning (`W`, `UnknownModel`). The policy checked alone looks fine.

## 7. Apply the policy

```bash
just demo routing-policy policy-apply
```

`policy-apply` checks the file against the pool, applies it, sets the pool's
`spec.policyRef` to it, and waits until it is in effect. A policy that `kinfctl`
rejects is not applied. Running `install` again leaves the `policyRef` set. Apply a
different file with `just demo routing-policy policy-apply path/to/policy.yaml`.
Like `install`, `policy-apply` never adopts what it did not create: if an
`InferencePolicy` with the file's name already exists and is not the one an earlier
`policy-apply` created, it changes nothing and says how to proceed. Applying the same
file again updates the policy it created. It attaches a policy only to the pool that
`install` created and recorded: if the namespace or the pool is not in the playground's
record (for example, a pool named `inference-pool` that you made yourself), it changes
nothing and tells you to run `install` first.

`status` shows the policy the pool's `policyRef` names (or `none`): that reference is
the source of truth for which policy is in effect. For that policy it reports:

- `attached=yes` when the pool's `policyRef` is this `kinference.buoyant.io`
  `InferencePolicy`;
- `adopted=yes` when Kinference has accepted the policy's current version for this pool
  (its `Accepted` condition is true for the latest generation and `status.referencedBy`
  lists the pool).

A policy is in effect only when both are `yes`. If the policy this checkout last
applied is a different one, or is no longer in the cluster, `status` says so too.

## 8. Run the scenarios

```bash
just demo routing-policy run busy-copies
just demo routing-policy run cache-vs-load
just demo routing-policy run broken-policy
```

Each scenario port-forwards to the gateway, the simulators, the provider stand-in and
Kinference's admin port (all on `127.0.0.1`), sends requests as the `research` tenant,
and prints a report. A line such as `[pass] step 2: expected ...; got ...` is one step.

**How to read a report.**

- Where a request went comes only from its own response (the `x-inference-pod` header,
  or a 403 refusal naming a rule), never from an expectation or a counter.
- `per the policy:` marks the policy's reading: why the policy should have sent the
  request there. `Kinference reported:` marks Kinference's own words, used only when it
  refused a request and named the rule. Kinference gives no reason for a 200.
- **Required checks** are the scenario's claims about the policy. Each is `pass`, `fail`
  or `inconclusive`. `pass`: the evidence matched. `fail`: it did not (for example a
  request went to the wrong copy, or the provider stand-in received something).
  `inconclusive`: the scenario could not establish that the conditions held (a queue did
  not settle, a request's destination could not be read), so it claims nothing either way.
  A failed or inconclusive step explains itself with `the policy intended:`, not
  `per the policy:`, because that is not what happened.
- **Findings** are capability findings, such as "cache steered the choice". They are
  reported and never scored.
- **Observations** (step 5 of cache-vs-load) are reported and never scored. The summary
  prints one as `observation (not scored)`.
- The exit code is `0` only when every required check passed, and `1` when any required
  check failed or was inconclusive. Findings and observations never change it. A
  scenario that stops with an `[error]` line (Listing 1 not in effect, a port taken, a
  forward that would not start) also exits 1 and prints no summary.

Because the model servers are simulators, a "busy" copy is one the scenario holds busy
by keeping requests open on it, and a "warm" copy is one the scenario sent a long prompt
to directly. Timings are simulated, and none of this is a performance figure.

### busy-copies

Listing 1's `avoid-busy-replicas` exclusion, step by step. All four steps are required checks.

1. Both copies idle: a research request is served by a local copy.
2. The copy that served step 1 is made busy (queue above 2): the next request goes to
   the other copy.
3. Both copies busy: the request is refused with HTTP 403 naming the rule, and the
   provider stand-in receives nothing.
4. The load is removed: requests are served again (two requests).

The three sample reports in this section come from a run with `PROVIDER=existing` on a
kind cluster, which is why the context in their headers is `kind-kinference-playground`;
with `lima` or `libvirt` the context is `kinference-playground`. Each was run once, and
pod names and request ids differ from run to run.

Sample report (exit 0). Per-request detail is trimmed where marked with `…`; the lines
shown are unchanged, and every verdict, evidence and summary line is kept.

```text
== scenario busy-copies (context kind-kinference-playground, namespace kinference-playground)
Kinference 0.1.0-alpha.8. The model servers are simulators: every timing here is simulated, not a measurement of real inference.
policy in effect: sensitive-local (spec sha256 12afb7204702e729ce27b1aadefc8878e0f0dac553ca3adfb19f3040a0d789a4), attached=yes adopted=yes
Listing 1 (sensitive-local, spec sha256 12afb7204702e729ce27b1aadefc8878e0f0dac553ca3adfb19f3040a0d789a4) is in effect: attached to pool inference-pool and adopted by Kinference
…
-- step 1: both copies idle
  preconditions: copy-a idle=settled, copy-b idle=settled
[busy-copies.sh] send step-1: request kpg-1795600985-f4e7afa0-step-1, HTTP 200, x-inference-pod 'copy-a-8566b7d85d-9k4lf', destination copy-a
[pass] step 1: expected a local copy (copy-a or copy-b); got copy-a (HTTP 200); per the policy: neither copy had more than 2 queued prompts, so neither was dropped, and the research rule considers only local copies
-- step 2: the copy that served step 1 made busy
…
[busy-copies.sh] send step-2: request kpg-1795601012-3ef26b80-step-2, HTTP 200, x-inference-pod 'copy-b-75ffdbd799-vv8wd', destination copy-b
…
  preconditions: copy-a above 2 before=settled, copy-b at or below 2 before=settled, copy-a above 2 after=settled, copy-b at or below 2 after=settled
[pass] step 2: expected copy-b (the copy step 1 did not use); got copy-b (HTTP 200); per the policy: copy-a had more than 2 queued prompts, so avoid-busy-replicas dropped it; copy-b did not, so it was the only copy left
-- step 3: both copies busy
…
[busy-copies.sh] send step-3: request kpg-1795601042-f324641c-step-3, HTTP 403, x-inference-pod '', destination none, rule sensitive-workloads-stay-local
…
[busy-copies.sh] provider_saw kpg-1795601042-f324641c-step-3: absent: provider-standin-9555ccbb4-mtzrm's log since 2026-11-25T10:04:02Z has the marker kpg-1795601042-f324641c-step-3-marker but not kpg-1795601042-f324641c-step-3
  preconditions: copy-a above 2 before=settled, copy-b above 2 before=settled, copy-a above 2 after=settled, copy-b above 2 after=settled
  provider stand-in log for kpg-1795601042-f324641c-step-3: absent (absent: it received nothing; uncovered: its log cannot show that)
[pass] step 3: expected refused (HTTP 403) by rule sensitive-workloads-stay-local, nothing sent to the provider stand-in; got none (HTTP 403, rule sensitive-workloads-stay-local); Kinference reported: every candidate was excluded by rule `sensitive-workloads-stay-local` (per the policy: both copies had more than 2 queued prompts, so no local copy was left and onEmpty is Reject; the research rule never considers the provider stand-in)
-- step 4: load removed
…
  preconditions: copy-a idle=settled, copy-b idle=settled
[busy-copies.sh] send step-4.1: request kpg-1795601208-eaebea48-step-4.1, HTTP 200, x-inference-pod 'copy-a-8566b7d85d-9k4lf', destination copy-a
[pass] step 4.1: expected a local copy (copy-a or copy-b); got copy-a (HTTP 200); per the policy: the held requests were stopped and both copies worked through their queues, so neither had more than 2 queued prompts
[busy-copies.sh] send step-4.2: request kpg-1795601208-8c4f1106-step-4.2, HTTP 200, x-inference-pod 'copy-a-8566b7d85d-9k4lf', destination copy-a
[pass] step 4.2: expected a local copy (copy-a or copy-b); got copy-a (HTTP 200); per the policy: the held requests were stopped and both copies worked through their queues, so neither had more than 2 queued prompts
== summary (Kinference 0.1.0-alpha.8; timings are simulated)
required check: busy-copies step 1: both copies idle, a research request is served locally: pass
required check: busy-copies step 2: the copy step 1 used is busy, the request goes to the other copy: pass
required check: busy-copies step 3: both copies busy, the request is refused naming the rule and the provider stand-in receives nothing: pass
required check: busy-copies step 4: load removed, requests are served again: pass
result: all 4 required check(s) passed (findings are reported, never scored)
```

### cache-vs-load

Whether a cached prompt prefix moves Kinference's choice, and how the busy rule
overrides it.

1. Caches reset, `copy-a` warmed directly with a long prompt P, P sent through the
   gateway. Expected: `copy-a`.
2. Caches reset, `copy-b` warmed the same way, P sent through the gateway. Expected: `copy-b`.
   Steps 1 and 2 together decide the finding "cache steered the choice".
3. The control: a fresh prompt that shares no prefix with P, both copies idle. It shows
   where a request goes with no cache advantage. Reported, not scored.
4. `copy-a` warm with P and busy, `copy-b` cold and idle: P goes to `copy-b`. This is
   the one required check: the busy rule excludes a warm copy.
5. `copy-a` warm and lightly loaded (below the limit, so both stay eligible), `copy-b`
   cold and idle: which copy Kinference picks. An observation, not scored.

**How to read the cache result.** The finding "cache steered the choice" is
`demonstrated` only when step 1 went to `copy-a` and step 2 went to `copy-b`, with every
cache reset and warm verified, both copies idle before each step, and the pool's
membership unchanged between them. It rests on one request in each of steps 1 and 2,
so it is a single observation of each, not a measurement. If both steps ran under those
conditions and the requests did not follow the warm copy, the finding is
`not-demonstrated`. If a reset, a warm, an idle wait or the pool's membership could not
be verified, the finding is `inconclusive`: the scenario cannot say either way.

Step 5 is never scored. When it lands on the same copy as the no-cache control (step 3),
it cannot tell a cache preference from whatever decides Kinference's choice when no copy
has an advantage, so do not read it as "cache beat load". Only a step 5 that differs
from the control would point at the cache, and even then it is one request. The
scored claim about load is step 4: a busy copy is excluded even when it holds the prefix.

Sample report (exit 0), trimmed where marked with `…`:

```text
== scenario cache-vs-load (context kind-kinference-playground, namespace kinference-playground)
Kinference 0.1.0-alpha.8. The model servers are simulators: every timing here is simulated, not a measurement of real inference.
policy in effect: sensitive-local (spec sha256 12afb7204702e729ce27b1aadefc8878e0f0dac553ca3adfb19f3040a0d789a4), attached=yes adopted=yes
Listing 1 (sensitive-local, spec sha256 12afb7204702e729ce27b1aadefc8878e0f0dac553ca3adfb19f3040a0d789a4) is in effect: attached to pool inference-pool and adopted by Kinference
…
-- step 1: caches reset, copy-a warmed directly with P, P sent through the gateway
…
[cache-vs-load.sh] send step-1: request kpg-1795602566-6be3fe7e-step-1, HTTP 200, x-inference-pod 'copy-a-8566b7d85d-9k4lf', destination copy-a
  preconditions: copy-a idle=settled, copy-b idle=settled, caches reset=verified, copy-a warm=verified
[finding-input] step 1: expected copy-a (the warm copy); got copy-a (HTTP 200); per the policy: only copy-a held P's prefix in Kinference's cache index, and both copies were idle and eligible; the policy picks the copy with the lower predicted time to first token
-- step 2: caches reset, copy-b warmed directly with P, P sent through the gateway
…
[cache-vs-load.sh] send step-2: request kpg-1795602600-76999483-step-2, HTTP 200, x-inference-pod 'copy-b-75ffdbd799-vv8wd', destination copy-b
  preconditions: copy-a idle=settled, copy-b idle=settled, caches reset=verified, copy-b warm=verified
[finding-input] step 2: expected copy-b (the warm copy); got copy-b (HTTP 200); per the policy: only copy-b held P's prefix in Kinference's cache index, and both copies were idle and eligible; the policy picks the copy with the lower predicted time to first token
…
evidence: step 1 went to copy-a after the caches were reset and copy-a was warmed directly; step 2 went to copy-b after the caches were reset and copy-b was warmed directly
finding: cache steered the choice: demonstrated (pool membership unchanged: yes; resets, warms and idle waits: verified)
-- step 3: the control: a fresh prompt with no cached prefix, both copies idle
…
  preconditions: copy-a idle=settled, copy-b idle=settled, caches reset=verified
[cache-vs-load.sh] send step-3: request kpg-1795602620-7a1cd65c-step-3, HTTP 200, x-inference-pod 'copy-a-8566b7d85d-9k4lf', destination copy-a
[control] step 3: expected no particular copy (the control); got copy-a (HTTP 200); per the policy: no copy held any of the prompt's prefix, so this shows where a request goes with no cache advantage
-- step 4: copy-a warm with P and busy, copy-b cold and idle
…
[cache-vs-load.sh] send step-4: request kpg-1795602683-5e66ee49-step-4, HTTP 200, x-inference-pod 'copy-b-75ffdbd799-vv8wd', destination copy-b
…
  preconditions: copy-a idle at start=settled, copy-b idle at start=settled, caches reset=verified, copy-a warm=verified, copy-a above 2 before=settled, copy-b idle before=settled, copy-a above 2 after=settled, copy-b at or below 2 after=settled
[pass] step 4: expected copy-b (the cold, idle copy); got copy-b (HTTP 200); per the policy: copy-a held P's prefix but had more than 2 queued prompts, so avoid-busy-replicas dropped it; copy-b was the only copy left
…
-- step 5: copy-a warm with P and lightly loaded, copy-b cold and idle (an observation, not scored)
…
[cache-vs-load.sh] send step-5: request kpg-1795602893-c380bb4f-step-5, HTTP 200, x-inference-pod 'copy-a-8566b7d85d-9k4lf', destination copy-a
…
  preconditions: copy-a idle at start=settled, copy-b idle at start=settled, caches reset=verified, copy-a warm=verified, copy-a above 0 before=settled, copy-a at or below 2 before=settled, copy-b idle before=settled, copy-a above 0 after=settled, copy-a at or below 2 after=settled, copy-b at or below 2 after=settled
[observation] step 5: expected no scored outcome (an observation); got copy-a (HTTP 200); per the policy: both copies were eligible: copy-a held P's prefix with a light queue, copy-b was cold and idle; the policy picks the lower predicted time to first token
observation: observed: Kinference picked copy-a; the no-cache control (step 3) went to copy-a; reported, not scored
…
end: copy-a idle after the light load: settled
== summary (Kinference 0.1.0-alpha.8; timings are simulated)
required check: cache-vs-load step 4: the warm copy is busy, P goes to the cold idle copy: pass
capability finding: cache steered the choice (cache-vs-load steps 1 and 2): demonstrated
observation (not scored): step 5: cache against light load (cache-vs-load step 5): observed: Kinference picked copy-a; the no-cache control (step 3) went to copy-a; reported, not scored
result: all 1 required check(s) passed (findings are reported, never scored)
```

### broken-policy

Runs `kinfctl check` against the two files `policies/mistakes/unknown-model.yaml` and
`policies/mistakes/missing-local-backend.yaml` (a file you add there is not picked up),
with the pool as context,
and prints `kinfctl`'s own diagnostics as it wrote them. The required check for each
file is that `kinfctl` flags it (`policy-check` exit 1 with `E` or `W` lines). If
`kinfctl` accepts it, the check fails; if `kinfctl` could not check it, or the
playground hit an error, the check is inconclusive and says why. This scenario sends no
requests and opens no port-forwards.

Sample report (exit 0), complete:

```text
== scenario broken-policy (context kind-kinference-playground, namespace kinference-playground)
Kinference 0.1.0-alpha.8. The model servers are simulators: every timing here is simulated, not a measurement of real inference.
policy in effect: sensitive-local (spec sha256 12afb7204702e729ce27b1aadefc8878e0f0dac553ca3adfb19f3040a0d789a4), attached=yes adopted=yes
Listing 1 (sensitive-local, spec sha256 12afb7204702e729ce27b1aadefc8878e0f0dac553ca3adfb19f3040a0d789a4) is in effect: attached to pool inference-pool and adopted by Kinference
-- kinfctl check policies/mistakes/unknown-model.yaml, against pool inference-pool (context kind-kinference-playground); kinfctl's output follows unchanged
policies/mistakes/unknown-model.yaml: kinference-playground/unknown-model
W   spec.rules[0].route.consider[0].models.names[0]: UnknownModel: rule `sensitive-workloads-stay-local`: no destination of pool kinference-playground/inference-pool declares a model named `example/NoSuchModel-70B`, by name or alias, so nothing matches it. Declared: sim-model. If an engine serves `example/NoSuchModel-70B` without declaring it, add it to that worker set's `spec.models`

1 policy checked, 1 with findings: 0 error(s), 1 warning(s)
[pass] policies/mistakes/unknown-model.yaml: expected kinfctl to flag it; flagged by kinfctl (exit 1; kinfctl counted 0 error(s), 1 warning(s))
-- kinfctl check policies/mistakes/missing-local-backend.yaml, against pool inference-pool (context kind-kinference-playground); kinfctl's output follows unchanged
policies/mistakes/missing-local-backend.yaml: kinference-playground/missing-local-backend
E   spec.rules[0].route.exclude[0].drop.queuedPrompts: DropTermWrongClass: rule `sensitive-workloads-stay-local` exclusion `avoid-busy-replicas`: `queuedPrompts` exists only for Local candidates, and this exclusion does not pin `backend.type` to Local, so it silently never drops a candidate of the other class. Add `backend: {type: Local}` to say what you mean

1 policy checked, 1 with findings: 1 error(s), 0 warning(s)
[pass] policies/mistakes/missing-local-backend.yaml: expected kinfctl to flag it; flagged by kinfctl (exit 1; kinfctl counted 1 error(s), 0 warning(s))
== summary (Kinference 0.1.0-alpha.8; timings are simulated)
required check: broken-policy: kinfctl check flags policies/mistakes/unknown-model.yaml: pass
required check: broken-policy: kinfctl check flags policies/mistakes/missing-local-backend.yaml: pass
result: all 2 required check(s) passed (findings are reported, never scored)
```

## 9. Clean up

```bash
just demo routing-policy uninstall     # deletes everything the playground recorded, and nothing else
just demo routing-policy cluster-down  # deletes the playground VM (existing: deletes nothing)
```

`uninstall` deletes only what `install` and `policy-apply` recorded in a ConfigMap in
`NAMESPACE`, including the policies you applied. Before
deleting anything it lists everything in the recorded namespaces and every custom
resource of the recorded CRDs. If it finds anything it did not record, it refuses,
deletes nothing and lists each refusal. That protects a cluster that is not as dedicated
as it should be: deleting a namespace deletes everything in it. The record is kept,
so after you deal with the listed objects you can run `uninstall` again.

`cluster-down` deletes the VM and its kubeconfig. Other files stay in
`demos/routing-policy/.state/`, among them what the playground downloaded (`kinfctl`
and the Gateway API manifest, kept for the next run) and the pool objects the last
`policy-check` read. To remove them too, delete `demos/routing-policy/.state/` after
`cluster-down`. With `libvirt`, `.state/` also holds the VM's ssh key pair (`ssh/`) and
cloud-init `user-data` and, for libvirt on this machine, the downloaded Ubuntu image
(`images/`); deleting `.state/` removes them. A remote libvirt host keeps the image in
`~/.cache/kinference-playground/images` on that host; delete that directory there to
remove it. With `lima`, Lima keeps the downloaded Ubuntu image in its own cache;
`limactl prune` removes it.

## Troubleshooting

- **A scenario was killed with SIGKILL and left `kubectl port-forward` processes
  running.** Other signals (Ctrl-C, SIGTERM) stop them. Find them with
  `pgrep -fl 'kubectl.*port-forward'`; the playground's are bound to `127.0.0.1` and
  forward `svc/...` in the demo's namespaces. Stop them with `kill <pid>` for each, or
  `pkill -f 'kubectl.*port-forward'` if nothing else of yours is forwarding. A scenario
  refuses to start when `GATEWAY_LOCAL_PORT` is already in use, and names the port.
- **`cluster-up`: the saved API port is taken (libvirt).** The port in `.state/api-port`
  is in use by another program. Free it, or delete `.state/api-port` and run `cluster-up`
  again to pick a new port.
- **`cluster-up`: the SSH control socket path is too long (libvirt, remote host).** A
  Unix socket path is limited to about 104 bytes, and ssh adds a suffix to the control
  path, so the playground refuses a path longer than 86 bytes and names it. The
  socket is made in `/tmp` by default (not `$TMPDIR`, which is long on macOS), so the
  error appears only when `PROVIDER_SOCKET_DIR` is set to a long directory. Set it, in
  your environment and not in `config.local.env`, to a shorter one.
- **`cluster-up`: timed out waiting for cloud-init (libvirt).** The VM's first-boot setup did not
  finish within 600 seconds. The error includes cloud-init's own output. Fix what it
  names, then `cluster-down` and `cluster-up` again.
- **`install` lists conflicts.** Something it would create already exists without the
  playground's record, or another Kinference, gateway or Gateway API install is present.
  It changed nothing. Remove those objects or use a dedicated cluster. For k3s v1.37,
  start it with `--disable=gateway-api-crd`.
- **`uninstall` refuses.** It found objects it did not record in a recorded namespace, or
  custom resources it could not tie to its record. It deleted nothing and kept the
  record. Remove or move the listed objects, then run it again.
- **A scenario stops with "the scenarios run only while Listing 1 as shipped ... is
  attached".** The message names the policy in effect now. Restore Listing 1 with
  `git checkout -- demos/routing-policy/policies/listing-1.yaml` if you edited it, then
  run `policy-apply` with the default file.

## Running the tests

```bash
just test    # needs bats, jq, kubectl and python3
```
