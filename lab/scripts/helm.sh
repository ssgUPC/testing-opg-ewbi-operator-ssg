#!/usr/bin/env bash
set -euo pipefail

usage() {
  echo "Usage: ${0##*/}" >&2
}

if [[ $# -ne 0 ]]; then
  usage
  exit 2
fi

if [[ "$(id -u)" -eq 0 ]]; then
  echo "Do not run as root; run as your login user (passwordless sudo required)." >&2
  exit 1
fi

if ! command -v helm >/dev/null 2>&1; then
  installer="$(mktemp)"
  trap 'rm -f "${installer}"' EXIT
  curl -fsSL https://raw.githubusercontent.com/helm/helm/main/scripts/get-helm-3 \
    -o "${installer}"
  chmod 700 "${installer}"
  sudo -n bash "${installer}"
  rm -f "${installer}"
  trap - EXIT
fi

evidence_dir="${HOME}/evidence"
mkdir -p "${evidence_dir}"
chmod 700 "${evidence_dir}"
helm version --short | tee "${evidence_dir}/helm-version.txt"
