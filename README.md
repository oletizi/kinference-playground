# kinference-playground

Run Kinference on one cluster and watch where each request goes.

The playground gives you a Kubernetes cluster with simulated model servers
(llm-d-inference-sim), Kinference, and a set of demos. Each demo is one use case: it brings an example
routing policy, a policy check, and canned test load that prints where each request went.

> **This is a teaching demo, not a deployment blueprint.** It takes deliberate shortcuts
> to keep the mechanics legible. Do not run this configuration in a real environment.
> See the demo's [PRODUCTION-NOTES.md](demos/routing-policy/PRODUCTION-NOTES.md).

**Timings are simulated.** The model servers are simulators, so nothing here is a
performance figure.

## Demos

| Demo | Use case |
|------|---------------|
| [routing-policy](demos/routing-policy/) | The example policy keeps the research tenant on local model copies, skips a busy copy, and refuses the request when no copy is left. |
| [provider-burst](demos/provider-burst/) | Requests are served on your own model copies and burst to an outside provider only when every copy is busy, while a tenant that must stay on the cluster fails closed. |
| [model-aliases](demos/model-aliases/) | Clients ask for a stable name such as “chat”, and with no policy attached Kinference serves it from a worker set that declares that name. |
| [batch-headroom](demos/batch-headroom/) | Batch work goes only to a model copy with room to spare and is refused when no copy has room, while interactive requests are still served. |
| [cheaper-model](demos/cheaper-model/) | Small requests go to a smaller model, and a latency budget picks a model by predicted speed; that the smaller model costs less is only assumed. The latency-budget scenario is held back: its refusal step cannot yet confirm that the request was never served, because the model servers’ logs rotate. |

## Running a demo

```bash
just demos                              # list demos
just demo routing-policy config         # run a demo target
just test                               # run the test suite (needs bats, jq, kubectl and python3)
```

Each demo lives under `demos/<name>/` with its own README, which takes you
from prerequisites through the cluster, the policy, the scenarios and cleanup. The
cluster setup every demo shares (the VM template, the manifests, the chart values, the
pins and the example config) is in `base/`. Local settings go in `config.local.env` and
runtime state in `.state/`, both at the top of the playground and shared by every demo,
so a cluster made for one demo serves the others; both are git-ignored.

Platforms: macOS arm64 (with Lima, or a remote libvirt host over SSH), Linux amd64 or
arm64 (with libvirt, local or on a remote host over SSH), or any dedicated, disposable Kubernetes cluster you already have.
Intel Macs are not supported, because `kinfctl` has no release for them.

Versions are pinned in `base/pins.env`; they are the versions the
playground was verified with.

## Docs site

`site/` holds a docs site built from the demos' own docs. Run it locally with
`just site-dev`; [site/README.md](site/README.md) covers the rest.
