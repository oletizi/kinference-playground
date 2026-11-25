# Routing policy with Kinference

> **This is a teaching demo, not a deployment blueprint.** It takes deliberate shortcuts
> to keep the mechanics legible, and the model servers are simulated. Do not run this
> configuration in a real environment. Timings are simulated, and nothing here is a
> performance figure.

This demo gives you one working example of Kinference routing policy: a Kubernetes
cluster with simulated model servers (llm-d-inference-sim), Kinference, an example
policy, a policy check, and canned test load that prints the policy's effects.

This page is a stub. Setup, policies and scenarios are added in later changes.

## The cluster

```bash
just demo routing-policy config        # create config.local.env, then edit it
just demo routing-policy cluster-up    # create (or reuse) the cluster
just demo routing-policy cluster-down  # delete the playground VM
```

`PROVIDER` in `config.local.env` says where the cluster comes from:

- **lima**: a VM on your laptop. The VM runs the Ubuntu 24.04 image pinned in
  `pins.env` (Lima checks its sha256) and k3s at the pinned version, without Traefik
  or the service load balancer. Lima forwards only the Kubernetes API server, to a
  free local port from 16443 up.
- **libvirt**: the same VM, managed with libvirt on this machine (`LIBVIRT_HOST`
  empty) or on an SSH host (`LIBVIRT_HOST=user@host`, key-based login). On a remote
  host every libvirt command runs over ssh, and the guest image is cached in
  `~/.cache/kinference-playground/images` there. The VM's address is on that host's
  libvirt network, which your machine cannot reach, so `cluster-up` opens an SSH
  port-forward, `127.0.0.1:<port>` here to the VM's port 6443 through
  `LIBVIRT_HOST`. It runs in the background (control socket
  `.state/api-tunnel.sock`, port in `.state/api-port`). Run `cluster-up` again to
  restore it, after a reboot for example; `cluster-down` closes it.
- **existing**: a cluster you already have, dedicated to this demo and disposable.
  The playground uses the context `KUBE_CONTEXT` from your kubeconfig and never
  creates or deletes the cluster; `cluster-down` deletes nothing.

For lima and libvirt, the kubeconfig is written only to `.state/kubeconfig`, with
the context `kinference-playground`; your `~/.kube/config` is not touched:

```bash
KUBECONFIG=.state/kubeconfig kubectl --context kinference-playground get nodes
```

The VM is marked as the playground's (a Lima template param, or the libvirt domain
title `kinference-playground`). If a VM named `VM_NAME` exists without that marker,
`cluster-up` and `cluster-down` stop and leave it alone; choose another `VM_NAME`.
Running `cluster-up` on the playground's running VM reuses it.
