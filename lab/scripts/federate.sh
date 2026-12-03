#!/usr/bin/env bash
set -euo pipefail

usage() {
  echo "Usage: ${0##*/} <fed-id>" >&2
}

if [[ $# -ne 1 ]]; then
  usage
  exit 2
fi

fed_id="$1"

if [[ ! "${fed_id}" =~ ^[a-z0-9]{3,20}$ ]]; then
  echo "fed-id must match ^[a-z0-9]{3,20}$" >&2
  exit 2
fi

if [[ "$(id -u)" -eq 0 ]]; then
  echo "Do not run as root; run as your login user (passwordless sudo required)." >&2
  exit 1
fi

hostname="$(hostnamectl status --static 2>/dev/null || hostname -s)"
if [[ "${hostname}" != "fm-guest" ]]; then
  echo "federate.sh must run on the GUEST (hostname fm-guest, got ${hostname})." >&2
  exit 1
fi

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
lab_dir="$(cd "${script_dir}/.." && pwd)"
# shellcheck source=../lab.env disable=SC1091
source "${lab_dir}/lab.env"
export KUBECONFIG="${KUBECONFIG:-${HOME}/.kube/config}"

# shellcheck disable=SC2153
namespace="${GUEST_NS}"
federation_name="fed-${fed_id}"
template="${lab_dir}/manifests/federation-guest.yaml.tpl"
manifest="${HOME}/evidence/federation-${fed_id}.yaml"

if [[ ! -f "${template}" ]]; then
  echo "Template not found at ${template}" >&2
  exit 1
fi

if ! command -v envsubst >/dev/null 2>&1; then
  echo "envsubst is not on PATH; run lab/scripts/base.sh first." >&2
  exit 1
fi

if ! command -v uuidgen >/dev/null 2>&1; then
  echo "uuidgen is not on PATH." >&2
  exit 1
fi

evidence_dir="${HOME}/evidence"
mkdir -p "${evidence_dir}"
chmod 700 "${evidence_dir}"

export FED_ID="${fed_id}"
INITIAL_DATE="$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
export INITIAL_DATE
export HOST_IP GUEST_IP HOST_NODEPORT GUEST_NODEPORT

country="DE"
# The operator derives this label itself; presetting it avoids a metadata patch
# that makes it send the create request twice.
FED_UUID="$(uuidgen --sha1 --namespace 00000000-0000-0000-0000-000000000000 --name "${fed_id}${country}")"
export FED_UUID

if kubectl get federation "${federation_name}" -n "${namespace}" >/dev/null 2>&1; then
  state="$(kubectl get federation "${federation_name}" -n "${namespace}" \
    -o jsonpath='{.status.state}' 2>/dev/null || true)"
  fcid="$(kubectl get federation "${federation_name}" -n "${namespace}" \
    -o jsonpath='{.status.federationContextId}' 2>/dev/null || true)"
  printf 'state=%s federationContextId=%s\n' "${state}" "${fcid}"
  echo "federation ${federation_name} already exists; use a new fed-id" >&2
  exit 1
fi

umask 077
# shellcheck disable=SC2016
envsubst '${FED_ID} ${FED_UUID} ${INITIAL_DATE} ${HOST_IP} ${HOST_NODEPORT} ${GUEST_IP} ${GUEST_NODEPORT}' \
  <"${template}" >"${manifest}"

kubectl apply --dry-run=server -f "${manifest}"
kubectl apply -f "${manifest}"

last_state=""
last_fcid=""
deadline=$((SECONDS + 180))
while (( SECONDS < deadline )); do
  state="$(kubectl get federation "${federation_name}" -n "${namespace}" \
    -o jsonpath='{.status.state}' 2>/dev/null || true)"
  fcid="$(kubectl get federation "${federation_name}" -n "${namespace}" \
    -o jsonpath='{.status.federationContextId}' 2>/dev/null || true)"

  if [[ "${state}" != "${last_state}" || "${fcid}" != "${last_fcid}" ]]; then
    printf 'state=%s federationContextId=%s\n' "${state}" "${fcid}"
    last_state="${state}"
    last_fcid="${fcid}"
  fi

  if [[ "${state}" == "FAILED" ]]; then
    echo "Federation ${federation_name} entered state FAILED" >&2
    kubectl logs -n "${namespace}" -l control-plane=controller-manager --tail=40 >&2 || true
    exit 1
  fi

  if [[ "${state}" == "AVAILABLE" && -n "${fcid}" ]]; then
    exit 0
  fi

  sleep 3
done

echo "Timed out after 180s waiting for federationContextId on ${federation_name}" >&2
kubectl logs -n "${namespace}" -l control-plane=controller-manager --tail=40 >&2 || true
exit 1
