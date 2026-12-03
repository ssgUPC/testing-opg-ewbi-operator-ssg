#!/usr/bin/env bash
set -euo pipefail

usage() {
  echo "Usage: ${0##*/} <host|guest>" >&2
}

if [[ $# -ne 1 ]]; then
  usage
  exit 2
fi

role="$1"
case "${role}" in
  host | guest) ;;
  *)
    usage
    exit 2
    ;;
esac

if [[ "$(id -u)" -eq 0 ]]; then
  echo "Do not run as root; run as your login user (passwordless sudo required)." >&2
  exit 1
fi

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
lab_dir="$(cd "${script_dir}/.." && pwd)"
# shellcheck source=../lab.env disable=SC1091
source "${lab_dir}/lab.env"
export KUBECONFIG="${KUBECONFIG:-${HOME}/.kube/config}"

case "${role}" in
  host)
    # shellcheck disable=SC2153
    namespace="${HOST_NS}"
    ;;
  guest)
    # shellcheck disable=SC2153
    namespace="${GUEST_NS}"
    ;;
esac

if ! command -v jq >/dev/null 2>&1; then
  echo "jq is not on PATH; run lab/scripts/base.sh first." >&2
  exit 1
fi

evidence_dir="${HOME}/evidence"
mkdir -p "${evidence_dir}"
chmod 700 "${evidence_dir}"

output_files=(
  nodes.txt
  namespaces.txt
  helm.txt
  workloads.txt
  crds.txt
  policies.txt
  federations.txt
  federation-status.json
  controller.log
  api.log
  events.txt
)

kubectl get nodes -o wide >"${evidence_dir}/nodes.txt"
kubectl get namespaces >"${evidence_dir}/namespaces.txt"
helm list -n "${namespace}" >"${evidence_dir}/helm.txt"

{
  printf '# pods -n %s\n' "${namespace}"
  kubectl get pods -n "${namespace}" -o wide
  printf '\n# services -n %s\n' "${namespace}"
  kubectl get services -n "${namespace}" -o wide
} >"${evidence_dir}/workloads.txt"

kubectl get crd -o custom-columns=NAME:.metadata.name \
  | grep 'opg\.ewbi\.katalis\.com$' >"${evidence_dir}/crds.txt" || true

{
  printf '# ValidatingAdmissionPolicy\n'
  kubectl get validatingadmissionpolicies
  printf '\n# ValidatingAdmissionPolicyBinding\n'
  kubectl get validatingadmissionpolicybindings
} >"${evidence_dir}/policies.txt"

kubectl get federations -n "${namespace}" \
  -o "custom-columns=NAME:.metadata.name,ROLE:.spec.federationData.relationType,STATE:.status.state,CONTEXT_ID:.status.federationContextId,EXPIRY:.status.federationExpiryDate" \
  >"${evidence_dir}/federations.txt"

kubectl get federations -n "${namespace}" -o json \
  | jq '[.items[] | {
      name: .metadata.name,
      labels: .metadata.labels,
      role: .spec.federationData.relationType,
      status: .status
    }]' \
  >"${evidence_dir}/federation-status.json"

kubectl logs -n "${namespace}" -l control-plane=controller-manager \
  --tail=300 --timestamps >"${evidence_dir}/controller.log" 2>&1 || true

kubectl logs -n "${namespace}" -l control-plane=katalis-fm-api \
  --tail=300 --timestamps >"${evidence_dir}/api.log" 2>&1 || true

kubectl get events -n "${namespace}" --sort-by='.lastTimestamp' \
  >"${evidence_dir}/events.txt"

ls -l "${output_files[@]/#/${evidence_dir}/}"
