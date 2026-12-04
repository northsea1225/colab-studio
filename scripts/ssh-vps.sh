#!/usr/bin/env bash
# SSH wrapper for the Colab Studio VPS controller (configured via .env)
set -euo pipefail
HERE="$(cd "$(dirname "$0")/.." && pwd)"

if [ -f "$HERE/.env" ]; then
  set -a
  # shellcheck disable=SC1091
  . "$HERE/.env"
  set +a
fi

VPS_HOST="${VPS_HOST:-}"
VPS_PORT="${VPS_PORT:-22}"
VPS_USER="${VPS_USER:-root}"
VPS_SSH_KEY="${VPS_SSH_KEY:-$HERE/secrets/id_ed25519_vps}"
VPS_KNOWN_HOSTS="${VPS_KNOWN_HOSTS:-}"

if [ -z "$VPS_HOST" ] || [ "$VPS_HOST" = "203.0.113.10" ]; then
  echo "ERROR: VPS_HOST is not configured. Copy .env.example to .env and set your VPS connection details." >&2
  exit 2
fi

if [[ "$VPS_SSH_KEY" != /* ]]; then
  VPS_SSH_KEY="$HERE/${VPS_SSH_KEY#./}"
fi

if [ ! -f "$VPS_SSH_KEY" ]; then
  echo "ERROR: SSH private key not found: $VPS_SSH_KEY (check VPS_SSH_KEY in .env)." >&2
  exit 2
fi

SSH_OPTS=(
  -i "$VPS_SSH_KEY"
  -p "$VPS_PORT"
  -o BatchMode=yes
  -o IdentitiesOnly=yes
  -o ConnectTimeout=10
  -o ServerAliveInterval=15
  -o ServerAliveCountMax=3
)

if [ -n "$VPS_KNOWN_HOSTS" ]; then
  if [[ "$VPS_KNOWN_HOSTS" != /* ]]; then
    VPS_KNOWN_HOSTS="$HERE/${VPS_KNOWN_HOSTS#./}"
  fi
  if [ -f "$VPS_KNOWN_HOSTS" ]; then
    SSH_OPTS+=(-o StrictHostKeyChecking=yes -o "UserKnownHostsFile=$VPS_KNOWN_HOSTS")
  fi
fi

exec ssh "${SSH_OPTS[@]}" "${VPS_USER}@${VPS_HOST}" "$@"
