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
    namespace="${HOST_NS}"
    url="http://${GUEST_IP}:${GUEST_NODEPORT}/"
    ;;
  guest)
    namespace="${GUEST_NS}"
    url="http://${HOST_IP}:${HOST_NODEPORT}/"
    ;;
esac

evidence_dir="${HOME}/evidence"
mkdir -p "${evidence_dir}"
chmod 700 "${evidence_dir}"

epoch="$(date +%s)"
pod_name="probe-${epoch}"

kubectl run "${pod_name}" -n "${namespace}" \
  --image="curlimages/curl:8.10.1" \
  --restart=Never \
  --command -- \
  curl -s -o /dev/null -w '%{http_code}' --max-time 8 "${url}"

phase=""
deadline=$((SECONDS + 60))
while (( SECONDS < deadline )); do
  phase="$(kubectl get pod "${pod_name}" -n "${namespace}" \
    -o jsonpath='{.status.phase}' 2>/dev/null || true)"
  if [[ "${phase}" == "Succeeded" || "${phase}" == "Failed" ]]; then
    break
  fi
  sleep 1
done

if [[ "${phase}" != "Succeeded" && "${phase}" != "Failed" ]]; then
  echo "Timed out after 60s waiting for probe pod ${pod_name}" >&2
fi

code="$(kubectl logs "${pod_name}" -n "${namespace}" 2>/dev/null | tr -d '[:space:]' || true)"
kubectl delete pod "${pod_name}" -n "${namespace}" --ignore-not-found --wait=false

timestamp="$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
line="${timestamp} ${role} -> ${url} HTTP ${code}"
printf '%s\n' "${line}" | tee -a "${evidence_dir}/probe.txt"

if [[ -z "${code}" || "${code}" == "000" ]]; then
  exit 1
fi
