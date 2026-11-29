# Production notes: how this demo simplifies

This is a teaching demo. It takes deliberate shortcuts so the mechanics of a Kinference
routing policy stay legible in one sitting. This page lists each shortcut and what a real
deployment does instead. It is not a hardening guide, and nothing in this repository is
a deployment blueprint. Read the [README](README.md) first.

For what Kinference itself supports in a real installation, use the Kinference
documentation. This page describes only where this playground departs from one.

## The model servers are simulators

- **Shortcut.** Both local copies (`copy-a`, `copy-b`) and the provider stand-in run
  [llm-d-inference-sim](https://github.com/llm-d/llm-d-inference-sim). It echoes prompts
  and produces no real inference. It needs no GPU, so the demo runs on a laptop.
- **Consequence.** Every latency, queue length and cache signal in a report comes from a
  simulator. Nothing here is a performance figure, and the demo says nothing about how
  real model servers behave under load.
- **Instead.** Real vLLM (or another supported engine) workers on GPU nodes, sized for
  the models and tenants you serve. You would check policy behaviour against those
  workers, with your own traffic.

## The load is synthetic

- **Shortcut.** The scenarios hold requests open to make a copy look busy, and warm a
  copy's cache by sending a prompt to it directly.
- **Instead.** Real tenants send real traffic. Whether a copy is busy is a property of
  that traffic, not something a test arranges. Policies are exercised in a staging
  environment you control, and watched through Kinference's per-tenant metrics.

## The provider stand-in is not an external provider

- **Shortcut.** The "provider" is a third simulator pod in a second namespace
  (`<NAMESPACE>-provider`), reached over plain HTTP with no credentials. It exists so a
  local-only rule has a non-local destination to refuse.
- **Instead.** An external provider is reached over the internet with TLS and an
  API credential held in a Kubernetes Secret (or a secret manager) that only the
  platform team can read. You also decide what may be sent off-cluster, which is what a
  policy like the example policy (`policies/example-policy.yaml`) is for.

## The `x-tenant` header is not authentication

- **Shortcut.** The tenant is whatever the client puts in the `x-tenant` header. Anyone
  who can reach the gateway can claim to be `research`, or any other tenant.
- **Instead.** Tenant identity comes from something the client cannot forge: an
  authenticated credential checked at the gateway, or mutual TLS identity, with the
  header set or verified by the platform. A policy that keeps sensitive work local is
  only as strong as the identity it matches on.

## The gateway is reached by port-forward

- **Shortcut.** The gateway Service is `ClusterIP`. The scenarios reach it with
  `kubectl port-forward` on `127.0.0.1`. There is no `LoadBalancer`, no Ingress and no
  public address, by design.
- **Instead.** A gateway exposed the way your platform exposes other services: a
  `LoadBalancer` Service or an ingress layer, with a stable address, DNS, and rate and
  connection limits at the edge.

## No TLS

- **Shortcut.** Traffic between the client, the gateway, the simulators and the provider
  stand-in is plain HTTP.
- **Instead.** TLS at the gateway for clients, and encrypted, authenticated traffic
  between components (a service mesh, or TLS configured on each hop).

## One node, one replica of everything

- **Shortcut.** The cluster is a single node (k3s in a VM, or the one you give it).
  Each simulator copy, the provider stand-in and the Kinference components run as a
  single replica. Nothing survives a node loss.
- **Instead.** Several nodes across failure domains, more than one replica of the
  control-plane components and the gateway, disruption budgets, and worker pools sized
  to the models you serve.

## Pinned alpha versions

- **Shortcut.** The pins in [`base/pins.env`](../../base/pins.env) are alpha releases of Kinference and
  the gateway charts (and kinfctl), chosen because the playground was verified with them.
  Policy field names and behaviour may differ in other releases.
- **Instead.** Choose versions on the support and stability guarantees of the release
  you adopt, read its release notes before each upgrade, and pin by digest where you can.
  Treat the playground's pins as a record of what was verified, not a recommendation.

## The policy is applied by hand

- **Shortcut.** `policy-apply` runs `kinfctl check`, applies the file with `kubectl`
  and sets the pool's `policyRef`, all from your shell.
- **Instead.** Policies live in git and are reviewed like code. `kinfctl check` runs in
  CI against the pool's resources, so a policy that fails the check never merges. A
  GitOps controller (or your usual deployment pipeline) applies it, and a rollback is a
  revert.

## Cluster-wide installs and ownership by record

- **Shortcut.** `install` adds Gateway API CRDs and Kinference CRDs, which are
  cluster-scoped, and the demo needs a dedicated disposable cluster so it can refuse on
  any conflict. It tracks what it created in a record (a ConfigMap) and deletes only
  that.
- **Instead.** Cluster-wide components are installed once by the platform team, with
  their own lifecycle and upgrade plan. Kinference shares a cluster with other workloads
  under normal RBAC and namespaces, and nothing about it is torn down by a demo script.

## Minimal pod hardening

- **Shortcut.** The simulator pods carry small resource requests and limits sized for a
  laptop VM, and the playground adds no network policies and no pod security settings
  of its own.
- **Instead.** Resource requests and limits sized from the models you serve, network
  policies that restrict who may reach the model servers (only the gateway), and pod
  security standards enforced by the cluster.

## No observability stack

- **Shortcut.** The reports read response headers, the provider stand-in's log and
  Kinference's admin port through port-forwards. There are no dashboards or alerts.
- **Instead.** Prometheus and Grafana (or your own stack) scraping Kinference's
  per-tenant metrics, with alerts on the signals your policies depend on, so a policy
  that stops matching what you intended is noticed.

## The VM provider choices

- **Shortcut.** The lima and libvirt providers create a throwaway VM with one k3s server
  node, install k3s from a pinned release by script, and write a kubeconfig into this
  checkout's `.state/`. For libvirt on a remote host, an SSH port-forward carries the
  Kubernetes API to your machine.
- **Instead.** A managed Kubernetes service or your own cluster tooling, with normal
  credential management and access to the API server. The VM exists only so the demo can
  run anywhere.
