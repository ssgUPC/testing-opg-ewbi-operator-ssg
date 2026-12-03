# Issues, findings and production changes

Times are UTC, 3 December 2026.

## Decision record: image source

The chart at `78c4ee1` references images tagged `v1.1.0`, built from an older commit.
Both images pulled from ghcr.io without credentials and are built for amd64
(`evidence/*/images.txt`). I used them in namespaced mode. If behaviour had differed
from the source I read, the fallback was to build both images from the checkout.

## Issues met during the work

### 1. kubectl over SSH: permission denied on the k3s kubeconfig

- **Symptom.** After the k3s install, `ssh fm-host 'kubectl get nodes'` failed with
  `open /etc/rancher/k3s/k3s.yaml: permission denied`. The install itself had reported
  the node Ready.
- **Diagnosis.** The script exports `KUBECONFIG` for itself. A new non-interactive SSH
  shell does not have it, and the k3s `kubectl` then falls back to the root-only file.
  `KUBECONFIG=~/.kube/config kubectl get nodes` worked.
- **Fix.** `k3s.sh` writes `export KUBECONFIG="$HOME/.kube/config"` as the first line
  of `~/.bashrc`. It has to be first because Ubuntu's `.bashrc` returns early for
  non-interactive shells.
- **Rejected alternative.** `--write-kubeconfig-mode 644` would make the cluster-admin
  credential readable by every user on the VM.

### 2. Upstream documentation does not match the code

The README and the two guides in `docs/` name images, a service
(`nearbyone-federation-api`), sample files and resource kinds (`File`, `Application`)
that are not in this commit. They also describe a HOST federation that must be created
by an admin beforehand; at this commit the HOST API creates it. I worked from the
chart templates, the handlers and `.github/workflows/e2e-federation-rest.yml`.

### 3. API path prefix

I first called `GET /operatorplatform/federation/v1/<contextId>/partner` and got
`400 no matching operation was found`. The server registers routes without a base URL
(`cmd/api/main.go`, `RegisterHandlers`), so the path is `GET /<contextId>/partner`.
The HOST still returns a `Location` header with the prefix on create
(`pkg/handler/server.go`), which points to a path it does not serve.

## Findings in the Federation Manager

### F1. GUEST operator sends the create request twice; federation ends FAILED

- **Observed.** Run `labtrial1` at 02:30:22. GUEST log
  (`evidence/guest/labtrial1-guest-controller.log`): "Using OPG API to create
  federation" twice, the first answered "200 (Create)", the second
  "error 409 ... already exists". HOST API log
  (`evidence/host/labtrial1-host-api-error.log`): "Failed to create federation ...
  already exists". HOST state `AVAILABLE`, GUEST state `FAILED`, same context ID on
  both. All reconciles happened within the same second.
- **Cause.** The GUEST operator sends the create request when `status.state` is empty.
  After a successful request it writes metadata first (it adds the label
  `opg.ewbi.katalis.com/id`) and status second. The metadata write triggers the next
  reconcile, which can read the resource before the status write is visible, sees an
  empty state and sends the request again. The HOST create is not idempotent, and the
  GUEST maps 409 to `FAILED` (`internal/rest/federation_rest.go`).
- **Scope.** The same logic is on `main` at `78c4ee1`, so building from source would
  not change it.
- **Workaround.** Create the resource with that label already set. The label is
  `fed-` + UUIDv5(nil namespace, federation ID + country code); `federate.sh` computes
  it with `uuidgen --sha1`. With the label present the operator has no metadata change
  to write after the request.
- **Test.** Run `labtrial2` at 02:37:18: one create request, one 200, no 409, GUEST
  `AVAILABLE` (`evidence/guest/controller.log`).
- **Confidence.** One run each way. Consistent with the cause, not a statistical proof.
- **Manual correction.** After saving the evidence I set the GUEST status of
  `fed-labtrial1` to `AVAILABLE` through the status subresource, to match the HOST. The
  operator did not reconcile after that change (last log entry for the resource is
  02:30:22), which also shows it does not react to status edits made from outside.
- **Proper fix.** Make the HOST create idempotent for an identical request, treat 409
  on the GUEST as "already created" and read the existing federation, and write status
  before metadata or re-read the resource from the API server before deciding it is new.

### F2. GET /<contextId>/partner crashes the request handler

- **Observed.** `curl http://10.7.224.12:30080/<contextId>/partner` returns
  `curl: (52) Empty reply from server`. HOST API log
  (`evidence/host/get-partner-panic.log`): "panic serving ... nil pointer dereference",
  stack `pkg/metastore/federation.go:106` called from `pkg/handler/server.go:390`.
  Reproduced twice.
- **Cause.** `GetFederation` reads `fed.Spec.MobileNetworkIds.Mcc`. `MobileNetworkIds`
  is optional and is not set in my manifest or in the upstream REST sample.
- **Impact.** Go's HTTP server recovers the panic and drops that connection. The pod
  kept running with 0 restarts and both federations stayed `AVAILABLE`. Because the API
  has no authentication, anyone who can reach the port can trigger it.
- **Proper fix.** Nil check on the optional field, a recover middleware that returns
  a 500 problem document, and a test for federations without optional fields.

### F3. GUEST never learns the federation expiry

`evidence/guest/federations.txt` shows expiry `<none>` for both federations while the
HOST has a date. The HOST API answers the create request before the HOST operator sets
the expiry, and the status callback for federations is not implemented. A guest that
does not know the expiry cannot renew in time.

### F4. No authentication, no transport security

- `pkg/handler/auth.go` accepts every request. `X-Client-ID` is sent by the client and
  not checked.
- Sample URLs are plain HTTP. The operator has a flag `--opg-insecure-skip-verify`.
- `clientSecret` is a plain string in the Federation spec: readable through the
  Kubernetes API, stored in etcd, present in `kubectl` output and backups.

### F5. Permissions and exposure in the chart

- API and operator use one service account (`katalis-fm-controller-manager`). The role
  allows `*` on all seven CRDs, get/list/watch on Secrets, create on Namespaces and
  full control of validating admission policies. A compromise of the network-facing
  API pod carries the operator's rights.
- Namespaced mode still installs a ClusterRole for admission policies. `clusterWide:
  false` limits what the operator watches, not everything it may change.
- The Service type is fixed to NodePort in `dist/chart/templates/federation/service.yaml`.
- The delete-protection policy
  (`dist/chart/templates/rbac/host_delete_protection_policy.yaml`) excepts
  `system:serviceaccount:host:guest-sa`, the account of the K8S technology. In REST
  mode deletions on the HOST are made by `katalis-fm-controller-manager`. Not tested.
- Images are referenced by tag with `pullPolicy: Always`; no digest pinning or
  signature check. NetworkPolicy templates exist and are disabled by default.

### F6. Lifecycle

A federation expires 24 hours after `initialDate`. The upstream sample carries a date
in the past, which would lock a federation at once. The project's end-to-end test
patches the HOST status by hand to keep the federation usable.

## What is good

Pods run as non-root with all capabilities dropped and the RuntimeDefault seccomp
profile. Images are distroless. Request bodies are validated against the OpenAPI
schema, which is what returned the 400 responses above. CRDs carry a keep policy. The
project runs two-cluster end-to-end tests in CI.

## Production changes, in priority order

1. **Authenticate partners.** OAuth2 client credentials against an identity provider
   (the chart already points at Hydra), token validation in the API, one client per
   partner.
2. **Mutual TLS between providers**, terminated at a gateway with managed certificates.
   Remove the skip-verify option from production builds.
3. **Fix F1 and F2** and add tests for retries and optional fields. Add a recover
   middleware.
4. **Expose through a gateway**, not a NodePort: ClusterIP Service, allow-list of
   partner addresses, rate and size limits.
5. **Secrets by reference**, external secret store, encryption at rest for etcd.
6. **Least privilege.** Separate service accounts for API and operator, no wildcard
   verbs, Secret access by name, default-deny NetworkPolicies with egress to the
   partner only.
7. **Supply chain.** Pin images by digest, sign and verify at admission, publish an
   SBOM, one multi-arch image name, pin tool versions in the install scripts.
8. **Lifecycle.** Return the expiry in the create response, implement the federation
   status callback, automatic renewal, alerts before expiry.
9. **Reliability.** Three-server control plane, more than one API replica, leader
   election for the operator, PodDisruptionBudgets, readiness probe on the API,
   idempotent callbacks with backoff.
10. **Operations.** Metrics and alerts on federation state, request correlation IDs,
    GitOps for values, tested backup and restore of custom resources.
11. **Automation.** Terraform for the cloud resources and cloud-init for k3s and Helm
    so that the lab can be created and destroyed in one step.

## Next experiments

- Create a fresh federation shortly before the review and check what the renewal logic
  did to the two existing ones.
- Repeat the federation with and without the preset label several times to measure how
  often F1 occurs.
- Delete a federation on the GUEST and capture the admission decision on the HOST.
- Mirror one Image from GUEST to HOST and patch its HOST status to see a callback.
