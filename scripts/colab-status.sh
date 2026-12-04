#!/usr/bin/env bash
# Read-only status check for Colab Studio (multi-GPU / multi-model / multi-account)
set -uo pipefail
HERE="$(cd "$(dirname "$0")/.." && pwd)"
if [ -f "$HERE/.env" ]; then
  set -a
  # shellcheck disable=SC1091
  . "$HERE/.env"
  set +a
fi

BASE_URL="${COLAB_STUDIO_BASE_URL:-https://llm.example.com}"
tmp_out=$(mktemp)
trap 'rm -f "$tmp_out"' EXIT

echo "=== Public endpoint ==="
code=$(curl -sS -m 15 -o "$tmp_out" -w "%{http_code}" "${BASE_URL}/api/tags" 2>/dev/null || echo "ERR")
echo "GET ${BASE_URL}/api/tags -> HTTP $code"
if [ "$code" = "200" ]; then
  cat "$tmp_out"; echo
fi

echo
"$HERE/scripts/ssh-vps.sh" '
echo "=== colab-qwen.service ==="
printf "enabled=%s active=%s\n" "$(systemctl is-enabled colab-qwen.service 2>/dev/null || true)" "$(systemctl is-active colab-qwen.service 2>/dev/null || true)"
cat /etc/colab-qwen/config.env 2>/dev/null || echo "IDLE_STOP_MINUTES=45 (default)"
echo "=== colab account pool ==="
if [ -f /opt/colab-qwen/accounts_manager.py ]; then
  /opt/colab-qwen/.venv/bin/python /opt/colab-qwen/accounts_manager.py list --live 2>&1 || true
else
  export GOOGLE_APPLICATION_CREDENTIALS=/etc/colab-qwen/adc.json
  COLAB=/opt/colab-qwen/.venv/bin/colab
  "$COLAB" --auth=adc sessions 2>&1 || true
  "$COLAB" --auth=adc usage 2>&1 || true
fi
echo "=== recent journal (15 lines) ==="
journalctl -u colab-qwen.service -n 15 --no-pager -a 2>&1 || true
'
