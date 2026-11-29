# Production notes: what this demo adds

This is a teaching demo, and nothing in this repository is a deployment blueprint. The
shortcuts every playground demo shares (simulated model servers, synthetic load, the
`x-tenant` header, no TLS, one node, pinned alpha versions, a policy applied by hand) are
listed in the routing-policy demo's [PRODUCTION-NOTES.md](../routing-policy/PRODUCTION-NOTES.md).
This page covers what this demo adds on top of those: it sends real requests to the
provider stand-in, and it leans on that stand-in to say where a request went. Read the
[README](README.md) first.

For what Kinference itself supports in a real installation, use the Kinference
documentation. This page describes only where this demo departs from one.

## The burst goes to a plain-HTTP stand-in

- **Shortcut.** When both local copies are busy, `burst-app` requests are served by the
  provider stand-in: a simulator pod in `<NAMESPACE>-provider`, reached over plain HTTP
  inside the cluster, with no credentials, no TLS and no cost. It answers every request
  it is sent, at once.
- **Consequence.** The demo shows the policy's choice: local first, the provider only on
  overflow, and never for a tenant the policy keeps local. It says nothing about how a
  real provider behaves. Authentication, TLS, rate limits, provider errors and timeouts,
  and what Kinference does when the provider fails are not exercised.
- **Instead.** An external provider is reached over the internet with TLS and an API
  credential held in a Kubernetes Secret (or a secret manager) that only the platform
  team can read. Before you let a tenant burst to it, decide what that tenant's requests
  may carry off the cluster, what the provider costs under overflow, and how you will
  notice when it fails. Check how your Kinference release handles a failing provider
  before you rely on it.

## The destination header comes from the stand-in

- **Shortcut.** The scenario reads where a provider-served request went from the
  response's `x-inference-pod` header, which names the provider stand-in's pod. The
  simulator stand-in sets that header itself: a request sent straight to it, bypassing
  Kinference and the gateway, returns the same header. Kinference does not add it.
- **Consequence.** That receipt is a property of the stand-in, not of Kinference. An
  external provider would not send `x-inference-pod`, so a provider-served response
  would name no destination.
- **Instead.** Use a per-request source you control: the provider's own request logs or
  usage records, matched by request ID, or a record kept on your side of the call.
  Kinference's `kinference_routed_requests_total` counts routed requests by destination,
  destination type and tenant, and `kinference_policy_decisions_total` counts decisions
  by outcome. They show that overflow and refusals are happening, but they are counters
  over all traffic, not a receipt for one request.

## "Nothing sent" is read from the stand-in's log

- **Shortcut.** To show that a refused `burst-restricted` request reached no provider,
  the scenario reads the provider stand-in's container log, bracketed by marker requests
  it sends straight to the stand-in before and after the request.
- **Instead.** Fail closed is a property of the policy (`restricted-stays-local` and
  `onEmpty: Reject`), so review the policy itself and check it with `kinfctl` in CI.
  To audit it in operation, use your egress controls and the provider's own records,
  not a container log that rotates.

## Who may burst is the client's claim

- **Shortcut.** Whether a request may go to the provider depends on its tenant, which
  is the `x-tenant` header the client sets. Any client can claim to be `burst-app` and
  get the provider, or claim not to be `burst-restricted`.
- **Instead.** Tenant identity comes from something the client cannot forge, set or
  verified by the platform at the gateway. A rule that keeps a tenant's requests on the
  cluster is only as strong as the identity it matches on.
