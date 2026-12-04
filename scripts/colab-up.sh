#!/usr/bin/env bash
# Start on-demand Colab Studio runtime (VPS -> configured GPU & model -> public endpoint)
set -euo pipefail
HERE="$(cd "$(dirname "$0")/.." && pwd)"
if [ -f "$HERE/.env" ]; then
  set -a
  # shellcheck disable=SC1091
  . "$HERE/.env"
  set +a
fi

SSH="$HERE/scripts/ssh-vps.sh"
BASE_URL="${COLAB_STUDIO_BASE_URL:-https://llm.example.com}"
VPS_LABEL="${VPS_LABEL:-vps-controller}"

cfg_line=$("$SSH" 'grep -E "^(GPU_TYPE|MODEL_NAME|OLLAMA_CONTEXT_LENGTH)=" /etc/colab-qwen/config.env 2>/dev/null | paste -sd " " - || true')
target_model=$(printf '%s\n' "$cfg_line" | tr ' ' '\n' | sed -n 's/^MODEL_NAME=//p' | tail -n 1)
target_base="${target_model%:latest}"
target_base="${target_base:-huihui_ai/Qwen3.8-abliterated}"

echo "Starting colab-qwen.service on ${VPS_LABEL} (${cfg_line:-default})..."
"$SSH" 'systemctl start colab-qwen.service && systemctl is-active colab-qwen.service'

echo "Waiting for ${BASE_URL}/api/tags (200) + model '${target_base}' ready (up to 12m)..."
for i in $(seq 1 72); do
  if resp=$(curl -sS -m 10 "${BASE_URL}/api/tags" 2>/dev/null) && echo "$resp" | grep -q "$target_base"; then
    echo "READY! Models at ${BASE_URL}/api/tags:"
    echo "$resp"
    exit 0
  fi
  if [ $((i % 3)) -eq 1 ]; then
    "$SSH" 'journalctl -u colab-qwen.service -n 5 --no-pager -o cat' 2>/dev/null || true
  fi
  sleep 10
done

echo "Timed out waiting for readiness. Recent logs:"
"$SSH" 'journalctl -u colab-qwen.service -n 30 --no-pager'
exit 1
