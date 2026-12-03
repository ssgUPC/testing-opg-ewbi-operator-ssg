# Architecture and request flow

## Deployment

```mermaid
flowchart LR
  subgraph HOSTVM["fm-host  10.7.224.12"]
    subgraph HK["k3s cluster, namespace host"]
      HAPI["EWBI API pod<br/>katalis-fm-fm-api :8080"]
      HOP["Operator pod<br/>katalis-fm-controller-manager"]
      HCR[("Federation CR<br/>relationType HOST")]
      HSVC["Service katalis-fm-api<br/>NodePort 30080"]
    end
  end
  subgraph GUESTVM["fm-guest  10.7.224.11"]
    subgraph GK["k3s cluster, namespace guest"]
      GAPI["EWBI API pod<br/>katalis-fm-fm-api :8080"]
      GOP["Operator pod<br/>katalis-fm-controller-manager"]
      GCR[("Federation CR<br/>relationType GUEST")]
      GSVC["Service katalis-fm-api<br/>NodePort 30081"]
    end
  end
  GCR -- "1 watch" --> GOP
  GOP -- "2 POST /partner over private LAN" --> HSVC
  HSVC --> HAPI
  HAPI -- "3 create" --> HCR
  HCR -- "4 reconcile" --> HOP
  HAPI -- "5 HTTP 200 with context ID" --> GOP
  GOP -- "6 status" --> GCR
  HOP -. "callbacks for child resources" .-> GSVC
  GSVC --> GAPI
```

Each VM is its own cluster. Cluster DNS names such as
`katalis-fm-api.host.svc.cluster.local` from the upstream samples do not resolve across
clusters, so the two sides address each other by private IP and NodePort.

Public NICs carry SSH and outbound traffic only. Nothing related to EWBI listens for
the internet.

## Components installed by the chart

| Object | Purpose |
|---|---|
| Deployment `katalis-fm-fm-api` | REST server for the GSMA OPG Federation API v1.3.0 (Echo, port 8080) |
| Deployment `katalis-fm-controller-manager` | Operator; one controller per CRD |
| Service `katalis-fm-api` | NodePort in front of the API |
| 7 CRDs, group `opg.ewbi.katalis.com/v1beta1` | Federation, AvailabilityZone, Image, Artefact, ApplicationOnboarding, ApplicationDeployment, ConsumptionMonitoring |
| ServiceAccount `katalis-fm-controller-manager` | Used by both deployments |
| Role, RoleBinding, ClusterRole, ClusterRoleBinding | Operator permissions; the cluster-scoped pair covers admission policies |
| ValidatingAdmissionPolicy `opg-ewbi-host-delete-protection-policy-<ns>` | Blocks deletion of HOST-relation resources |

The operator also creates one admission policy per role at run time
(`opg-ewbi-fedhost-validation-policy`, `opg-ewbi-fedguest-validation-policy`) that
lists the valid federation context IDs.

## Federation flow as observed

Paths are the ones this implementation serves. The API registers its routes at the
root; the `/operatorplatform/federation/v1` prefix from the specification is not
served (a request with the prefix returns 400 "no matching operation was found").

| # | Where | What happens | Source | Evidence |
|---|---|---|---|---|
| 1 | GUEST | `kubectl apply` creates a Federation with `relationType: GUEST`, `technologyType: REST` | `lab/manifests/federation-guest.yaml.tpl` | `guest/federation-labtrial2.yaml` |
| 2 | GUEST operator | First reconcile adds the finalizer. Second reconcile sees an empty `status.state` and sends `POST /partner` to `restOptions.tokenUrl` with header `X-Client-ID` | `internal/controller/federation_controller.go`, `internal/rest/federation_rest.go` (CreateFederation), `internal/opg/opg.go` | `guest/controller.log`: "Using OPG API to create federation" |
| 3 | HOST API | Validates the body against the OpenAPI schema and creates a Federation named `fed-<uuid5(id + country)>` with `relationType: HOST`. Answers 200 with the context ID | `pkg/handler/server.go` (CreateFederation), `pkg/metastore/federation.go` | `host/federations.txt` |
| 4 | HOST operator | Sets `federationContextId`, state `AVAILABLE`, expiry = initialDate + 24 h, renewal = initialDate + 23 h; adds the ID to the host validation policy | `internal/controller/federation_controller.go` | `host/controller.log`, `host/federation-status.json` |
| 5 | GUEST operator | On HTTP 200 stores the context ID and sets state `AVAILABLE`; a later reconcile adds the ID to the guest validation policy | `internal/rest/federation_rest.go` | `guest/controller.log`: "200 (Create)" |

The context ID is deterministic: UUIDv5 over the federation ID, the initial date in
milliseconds and the country code (`pkg/uuid/uuid.go`). Both sides can compute it; I
recomputed both observed values from that formula.

## What the flow does not include in this version

- **No status callback for the Federation object.** `UpdateFederationStatus` in
  `internal/rest/federation_rest.go` logs "not implemented". The GUEST learns its state
  from the HTTP response only. `partnerStatusLink` is used for child resources.
- **No expiry on the GUEST.** The HOST API answers before the HOST operator has set the
  expiry date, so the response carries none. `guest/federations.txt` shows `<none>`.
- **No authentication.** `pkg/handler/auth.go` accepts every request; the middleware
  carries the comment "TODO: Integration with IdP".

## Network path of one request

GUEST operator pod (pod network 10.42.0.0/16) -> node fm-guest -> private LAN
10.7.224.0/23 -> fm-host:30080 -> kube-proxy NodePort rule -> API pod :8080.
`lab/scripts/probe.sh` tests this path from a pod, because a test from the VM shell
skips the pod network.
