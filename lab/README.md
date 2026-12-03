# Federation Manager lab: HOST and GUEST on two VMs

This folder holds everything I added to deploy the OPG EWBI Federation Manager on two
Ubuntu VMs and to federate a GUEST provider with a HOST provider over REST. The
upstream code is unchanged: `git diff --stat 78c4ee1 -- . ':!lab'` prints nothing.

Result in one line: both Federation Managers run, each side reaches the other, and a
federation created on the GUEST is `AVAILABLE` on both sides with the same
`federationContextId`. Two defects in the operator and API showed up on the way; they
are described in [docs/issues.md](docs/issues.md).

## Topology

| | HOST | GUEST |
|---|---|---|
| VM hostname | fm-host | fm-guest |
| Private IP (interface ens7) | 10.7.224.12 | 10.7.224.11 |
| Kubernetes | k3s, single node | k3s, single node |
| Namespace | host | guest |
| EWBI API Service | NodePort 30080 | NodePort 30081 |

Both VMs run on IONOS Cloud in one virtual data center. Each has a public NIC for SSH
and outbound traffic and a second NIC on a private LAN shared only by the two VMs. All
EWBI traffic uses the private LAN. A diagram and the request flow are in
[docs/architecture.md](docs/architecture.md).

VM size: Ubuntu 24.04.5 LTS, x86_64, 3.8 GiB RAM, 19 GB disk. The data center designer
shows 2 vCPUs per VM; `nproc` inside the VM reports 4.

## Versions

| Component | Version |
|---|---|
| Source | upstream `main` at commit `78c4ee1` (the code that was provided) |
| k3s | v1.37.2+k3s1 on both VMs, containerd 2.3.7-k3s1 |
| Helm | v3.22.1 |
| Chart | `dist/chart`, opg-ewbi-operator 1.1.0 |
| Operator image | ghcr.io/neonephos-katalis/katalis/fm-operator:v1.1.0, image ID f77fbb6ae2640, amd64 |
| API image | ghcr.io/neonephos-katalis/katalis/fm-api:v1.1.0, image ID 52fecb9bb68aa, amd64 |

Evidence: `evidence/*/k3s-version.txt`, `helm-version.txt`, `images.txt`, `helm.txt`.

## Decisions

- **k3s instead of kubeadm.** One binary, conformant, and it leaves enough of the 4 GB
  for the workload. A kubeadm cluster is closer to a production control plane but costs
  more memory and setup time, which this exercise does not need.
- **Traefik and ServiceLB disabled.** Nothing here needs an ingress controller or a
  load balancer, so they would only add pods and open ports.
- **One cluster per VM.** The brief asks for two control planes, and two independent
  clusters are what a federation between two providers looks like.
- **Private LAN plus NodePort.** The chart hard-codes a NodePort Service. Binding the
  node to the private address (`--node-ip`, `--flannel-iface`) and blocking the public
  side at the cloud firewall keeps the API off the internet.
- **REST technology, namespaced mode.** REST is the EWBI flow between providers. The
  K8S technology would give the guest a kubeconfig for the host cluster.
- **Published v1.1.0 images with the chart from `78c4ee1`.** The chart on `main`
  references these images. They are 25 commits older than the chart. Between the two,
  the Go changes are about 100 lines for the cluster-wide mode and the CRD schemas are
  the same, so I used the published images in namespaced mode. Both pulled without
  credentials.
- **20 GB disk instead of the 8 GB reference.** Ubuntu plus the k3s images leave little
  room on 8 GB, and disk pressure causes evictions that are unrelated to the task.
- **No Docker.** k3s ships containerd. Docker would only be needed to build images.

## Layout

```
lab/
  lab.env                          private IPs, interfaces, namespaces, NodePorts
  scripts/base.sh <host|guest>     hostname, packages, evidence folder
  scripts/k3s.sh <host|guest>      k3s server, kubeconfig for the user
  scripts/helm.sh                  Helm 3
  scripts/deploy.sh <host|guest>   render check, helm upgrade --install, rollout wait
  scripts/probe.sh <host|guest>    HTTP probe to the peer from a pod
  scripts/federate.sh <fed-id>     GUEST only: render and apply a Federation, wait
  scripts/evidence.sh <host|guest> collect outputs and logs into ~/evidence
  values/host.yaml, guest.yaml     Helm values
  manifests/federation-guest.yaml.tpl
  docs/architecture.md, issues.md
  evidence/host, evidence/guest
```

All scripts run as a normal user with passwordless sudo, refuse to run as root, and can
be run again without breaking a working setup.

## Reproduce

On each VM, after cloning this branch:

```
bash lab/scripts/base.sh  <host|guest>
bash lab/scripts/k3s.sh   <host|guest>   # on GUEST: INSTALL_K3S_VERSION=<HOST version>
bash lab/scripts/helm.sh
bash lab/scripts/deploy.sh <host|guest>
bash lab/scripts/probe.sh  <host|guest>
```

Then on the GUEST:

```
bash lab/scripts/federate.sh <fed-id>    # for example labguest1
```

And on both:

```
bash lab/scripts/evidence.sh <host|guest>
```

`lab.env` carries the addresses of this lab. For another environment change the four
IP and interface values.

## Results

| Area | Result | Evidence |
|---|---|---|
| Two VMs, two clusters | One Ready control-plane node each, registered with the private IP | `evidence/*/nodes.txt` |
| Deployment | Operator and API 1/1 Running on both sides, 0 restarts; 7 CRDs; release `federation` deployed | `workloads.txt`, `crds.txt`, `helm.txt` |
| Reachability GUEST to HOST | HTTP 400 from a pod in namespace guest to http://10.7.224.12:30080/ | `guest/probe.txt` |
| Reachability HOST to GUEST | HTTP 400 from a pod in namespace host to http://10.7.224.11:30081/ | `host/probe.txt` |
| Public exposure | Both NodePorts time out from outside (curl from my workstation, HTTP 000) | run by hand, output not stored |
| Federation `labtrial2` | GUEST `AVAILABLE`, HOST `AVAILABLE`, context ID c3359286-bae0-57af-94f2-0d883b6cd66e on both | `federations.txt`, `federation-status.json` |
| Federation `labtrial1` | HOST `AVAILABLE`; GUEST ended `FAILED`, later corrected by hand (see below) | `labtrial1-*` files |

HTTP 400 on `/` is the API's request validator rejecting a path that is not in the
OpenAPI spec. For a reachability test any HTTP status is a pass.

### What happened with the first federation

The first run (`labtrial1`) ended `FAILED` on the GUEST although the HOST had accepted
it and both sides held the same context ID. The GUEST operator had sent the create
request twice; the second got HTTP 409 and the operator recorded `FAILED`. I saved the
logs, set the GUEST status to `AVAILABLE` by hand so that it matches the HOST, and
changed the manifest so that the cause does not occur (the resource is created with the
label the operator would otherwise add). The second run (`labtrial2`) reached
`AVAILABLE` without intervention, with one create request and no 409. Details and the
code path are in [docs/issues.md](docs/issues.md).

One failing and one passing run fit the diagnosis. They do not prove a timing problem
is gone.

## Not tested

- Deleting a federation. The chart's delete-protection policy names a service account
  that belongs to the K8S technology, so I expect the REST delete path to be rejected.
- Child resources (Image, Artefact, ApplicationOnboarding, ApplicationDeployment) and
  their callbacks.
- Expiry and renewal. Both HOST federations expire on 2026-12-04 around 02:30 UTC. The
  controller code extends the expiry once when the renewal date passes; I have not
  observed that yet.
- TLS, authentication and cluster-wide mode.

## Security notes for this lab

- The EWBI API has no authentication (see issues.md). It is reachable only on the
  private LAN. The public NIC firewall allows TCP 22 from one source address.
- The private NICs have no firewall rules of their own. Only these two VMs are on that
  LAN.
- The Kubernetes API (6443) listens on all interfaces and relies on the same cloud
  firewall.
- `clientId` and `clientSecret` in the manifest are the public sample values from
  `config/samples/rest/federation.yaml`. Copies in `evidence/` have the secret redacted
  and public IPs replaced.
- No kubeconfig, token or key is stored in this repository.

## Cleanup

```
kubectl -n guest delete federations --all --wait=false     # GUEST first
helm uninstall federation -n <namespace>
kubectl get crds -o name | grep opg.ewbi.katalis.com | xargs kubectl delete
/usr/local/bin/k3s-uninstall.sh
```

Then delete the virtual data center so that volumes and IPs stop being billed.
