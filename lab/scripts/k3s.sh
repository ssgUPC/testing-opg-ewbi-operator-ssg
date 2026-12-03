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
# shellcheck source=../lab.env disable=SC1091
source "${script_dir}/../lab.env"

case "${role}" in
  host)
    node_ip="${HOST_IP}"
    node_nic="${HOST_NIC}"
    ;;
  guest)
    node_ip="${GUEST_IP}"
    node_nic="${GUEST_NIC}"
    ;;
esac

if [[ -z "${node_ip}" || -z "${node_nic}" ]]; then
  echo "Missing IP or NIC for role ${role} in lab.env" >&2
  exit 1
fi

if ! ip -4 addr show dev "${node_nic}" | grep -Fq "inet ${node_ip}/"; then
  echo "Expected ${node_ip} on interface ${node_nic}, but it is not configured." >&2
  exit 1
fi

evidence_dir="${HOME}/evidence"
mkdir -p "${evidence_dir}"
chmod 700 "${evidence_dir}"

kube_dir="${HOME}/.kube"
mkdir -p "${kube_dir}"
chmod 700 "${kube_dir}"

install_exec="server --disable traefik --disable servicelb --node-ip ${node_ip} --flannel-iface ${node_nic}"

if ! systemctl is-active --quiet k3s; then
  installer="$(mktemp)"
  trap 'rm -f "${installer}"' EXIT
  curl -fsSL https://get.k3s.io -o "${installer}"
  chmod 700 "${installer}"
  sudo -n env \
    INSTALL_K3S_EXEC="${install_exec}" \
    INSTALL_K3S_VERSION="${INSTALL_K3S_VERSION:-}" \
    bash "${installer}"
  rm -f "${installer}"
  trap - EXIT
fi

sudo -n install -m 600 -o "$(id -u)" -g "$(id -g)" \
  /etc/rancher/k3s/k3s.yaml "${kube_dir}/config"

bashrc="${HOME}/.bashrc"
kubeconfig_line="export KUBECONFIG=\"\$HOME/.kube/config\""
if [[ "$(head -n1 "${bashrc}" 2>/dev/null)" != "${kubeconfig_line}" ]]; then
  bashrc_tmp="$(mktemp "${bashrc}.XXXXXX")"
  {
    printf '%s\n' "${kubeconfig_line}"
    grep -Fxv "${kubeconfig_line}" "${bashrc}" 2>/dev/null || true
  } >"${bashrc_tmp}"
  chmod 644 "${bashrc_tmp}"
  mv "${bashrc_tmp}" "${bashrc}"
fi

export KUBECONFIG="${kube_dir}/config"

deadline=$((SECONDS + 180))
while (( SECONDS < deadline )); do
  if kubectl get nodes --no-headers 2>/dev/null | grep -q .; then
    break
  fi
  sleep 2
done

if ! kubectl get nodes --no-headers 2>/dev/null | grep -q .; then
  echo "Timed out after 180s: no nodes appeared in the cluster" >&2
  exit 1
fi

remaining=$((deadline - SECONDS))
if (( remaining <= 0 )); then
  echo "Timed out after 180s: nodes exist but did not become Ready" >&2
  exit 1
fi

if ! kubectl wait --for=condition=Ready node --all --timeout="${remaining}s"; then
  echo "Timed out after 180s waiting for node Ready" >&2
  exit 1
fi

k3s --version >"${evidence_dir}/k3s-version.txt" 2>&1
kubectl get nodes -o wide >"${evidence_dir}/nodes.txt"
