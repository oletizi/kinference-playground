# kinference-playground

A working example of Kinference routing policy on Kubernetes with simulated model servers.

The playground gives you a Kubernetes cluster with simulated model servers
(llm-d-inference-sim), Kinference, an example routing policy, a policy check, and canned
test load that prints the policy's effects.

> **This is a teaching demo, not a deployment blueprint.** It takes deliberate shortcuts
> to keep the mechanics legible. Do not run this configuration in a real environment.

**Timings are simulated.** The model servers are simulators, so nothing here is a
performance figure.

## Demos

| Demo | What it shows |
|------|---------------|
| [routing-policy](demos/routing-policy/) | An example Kinference routing policy, checked and exercised with canned test load. |

## Running a demo

```bash
just demos                    # list demos
just demo routing-policy <target>   # run a demo target
just test                     # run the test suite (needs bats, jq and python3)
```

Each demo is self-contained under `demos/<name>/` with its own README. Local settings go
in `config.local.env` and runtime state in `.state/`; both are git-ignored.
