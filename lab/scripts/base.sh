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
  host)
    hostname_target="fm-host"
    ;;
  guest)
    hostname_target="fm-guest"
    ;;
  *)
    usage
    exit 2
    ;;
esac

if [[ "$(id -u)" -eq 0 ]]; then
  echo "Do not run as root; run as your login user (passwordless sudo required)." >&2
  exit 1
fi

evidence_dir="${HOME}/evidence"

current_hostname="$(hostnamectl status --static 2>/dev/null || hostname -s)"
if [[ "${current_hostname}" != "${hostname_target}" ]]; then
  sudo -n hostnamectl set-hostname "${hostname_target}"
fi

sudo -n env DEBIAN_FRONTEND=noninteractive apt-get update
sudo -n env DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
  git curl jq ca-certificates gettext-base

mkdir -p "${evidence_dir}"
chmod 700 "${evidence_dir}"

ip -br a >"${evidence_dir}/interfaces.txt"
{
  uname -m
  nproc
  free -h
  df -h /
} >"${evidence_dir}/system.txt"
