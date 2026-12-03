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
repo_root="$(cd "${lab_dir}/.." && pwd)"
# shellcheck source=../lab.env disable=SC1091
source "${lab_dir}/lab.env"
export KUBECONFIG="${KUBECONFIG:-${HOME}/.kube/config}"

case "${role}" in
  host)
    namespace="${HOST_NS}"
    expected_nodeport="${HOST_NODEPORT}"
    ;;
  guest)
    namespace="${GUEST_NS}"
    expected_nodeport="${GUEST_NODEPORT}"
    ;;
esac

chart_dir="${repo_root}/dist/chart"
values_file="${lab_dir}/values/${role}.yaml"
rendered="${HOME}/evidence/rendered.yaml"

if [[ ! -d "${chart_dir}" ]]; then
  echo "Chart not found at ${chart_dir}" >&2
  exit 1
fi

if [[ ! -f "${values_file}" ]]; then
  echo "Values file not found at ${values_file}" >&2
  exit 1
fi

if ! command -v helm >/dev/null 2>&1; then
  echo "helm is not on PATH; run lab/scripts/helm.sh first." >&2
  exit 1
fi

evidence_dir="${HOME}/evidence"
mkdir -p "${evidence_dir}"
chmod 700 "${evidence_dir}"

helm template federation "${chart_dir}" -n "${namespace}" -f "${values_file}" \
  >"${rendered}"

crd_count="$(grep -c '^kind: CustomResourceDefinition$' "${rendered}" || true)"
if [[ "${crd_count}" -ne 7 ]]; then
  echo "Expected 7 CustomResourceDefinitions in render, got ${crd_count}" >&2
  exit 1
fi

if ! grep -Fq "nodePort: ${expected_nodeport}" "${rendered}"; then
  echo "Expected nodePort ${expected_nodeport} in render" >&2
  exit 1
fi

helm upgrade --install federation "${chart_dir}" \
  -n "${namespace}" --create-namespace -f "${values_file}"

print_rollout_debug() {
  local ns="$1"
  kubectl get pods -n "${ns}" -o wide
  kubectl get events -n "${ns}" --sort-by='.lastTimestamp' | tail -n 20
}

deadline=$((SECONDS + 180))
remaining=$((deadline - SECONDS))

if ! kubectl rollout status deployment \
  -l control-plane=controller-manager -n "${namespace}" \
  --timeout="${remaining}s"; then
  echo "Timed out after 180s waiting for controller-manager rollout" >&2
  print_rollout_debug "${namespace}"
  exit 1
fi

remaining=$((deadline - SECONDS))
if (( remaining <= 0 )); then
  echo "Timed out after 180s waiting for katalis-fm-api rollout" >&2
  exit 1
fi

if ! kubectl rollout status deployment \
  -l control-plane=katalis-fm-api -n "${namespace}" \
  --timeout="${remaining}s"; then
  echo "Timed out after 180s waiting for katalis-fm-api rollout" >&2
  print_rollout_debug "${namespace}"
  exit 1
fi

helm list -n "${namespace}"
kubectl get deployments -n "${namespace}"
kubectl get pods -n "${namespace}"
kubectl get services -n "${namespace}"
