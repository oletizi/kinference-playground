# kinference-playground

A working example of Kinference routing policy on Kubernetes with simulated model servers.

The playground gives you a Kubernetes cluster with simulated model servers
(llm-d-inference-sim), Kinference, an example routing policy, a policy check, and canned
test load that prints the policy's effects.

> **This is a teaching demo, not a deployment blueprint.** It takes deliberate shortcuts
> to keep the mechanics legible. Do not run this configuration in a real environment.
> See the demo's [PRODUCTION-NOTES.md](demos/routing-policy/PRODUCTION-NOTES.md).

**Timings are simulated.** The model servers are simulators, so nothing here is a
performance figure.

## Demos

| Demo | What it shows |
|------|---------------|
| [routing-policy](demos/routing-policy/) | An example Kinference routing policy, checked and exercised with canned test load. |
| [provider-burst](demos/provider-burst/) | Local copies first, burst to a provider stand-in when every copy is busy, and fail closed for a tenant that must stay local. |
| [model-aliases](demos/model-aliases/) | Stable model names: a request by an alias, by the upstream name, by an alias two worker sets share, and for a model nobody serves. |
| [batch-headroom](demos/batch-headroom/) | Batch work runs only on a copy with room to spare and is refused when no copy has room, while interactive work is still served locally. |
| [cheaper-model](demos/cheaper-model/) | A smaller model for small requests, and a latency budget on simulated predictions that serves a request within budget or refuses it. |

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
