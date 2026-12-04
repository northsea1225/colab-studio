#!/usr/bin/env bash
# Stop on-demand Colab Studio runtime and release GPU on whichever account owns it
set -euo pipefail
HERE="$(cd "$(dirname "$0")/.." && pwd)"
"$HERE/scripts/ssh-vps.sh" '
if [ -x /opt/colab-qwen/.venv/bin/python ] && [ -f /opt/colab-qwen/accounts_manager.py ]; then
  /opt/colab-qwen/.venv/bin/python /opt/colab-qwen/accounts_manager.py stop-all
else
  systemctl stop colab-qwen.service || true
  export GOOGLE_APPLICATION_CREDENTIALS=/etc/colab-qwen/adc.json
  /opt/colab-qwen/.venv/bin/colab --auth=adc stop -s qwen-uncensored || true
fi
echo "=== service ==="
systemctl is-active colab-qwen.service || true
echo "=== accounts ==="
/opt/colab-qwen/.venv/bin/python /opt/colab-qwen/accounts_manager.py list --live || true
'
