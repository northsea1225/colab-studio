#!/usr/bin/env bash
# Manage Google Colab accounts on the VPS controller for Colab Studio
set -euo pipefail
HERE="$(cd "$(dirname "$0")/.." && pwd)"
SSH="$HERE/scripts/ssh-vps.sh"
MGR="/opt/colab-qwen/.venv/bin/python /opt/colab-qwen/accounts_manager.py"

usage() {
  cat <<'EOF'
用法：
  scripts/colab-accounts.sh list                     # 实时查询所有账号余额与 GPU 权限
  scripts/colab-accounts.sh add [alias] [label]      # 新增 / 续期一个 Google 账号（浏览器 OAuth）
  scripts/colab-accounts.sh switch <id> [--stop-first]
  scripts/colab-accounts.sh enable <id>
  scripts/colab-accounts.sh disable <id>
  scripts/colab-accounts.sh remove <id>
  scripts/colab-accounts.sh failover <on|off>
  scripts/colab-accounts.sh min-cu <数值>
EOF
}

cmd="${1:-list}"
shift || true

case "$cmd" in
  list)
    raw=$("$SSH" "$MGR list --live")
    RAW_JSON="$raw" /usr/bin/python3 - <<'PY'
import json, os
d = json.loads(os.environ["RAW_JSON"])
print(f"服务: {d['service_active']} | 当前账号: {d['active']} | 自动切换: {'开启' if d['auto_failover'] else '关闭'} | 最低 CU 下限: {d['min_cu']:.1f} | 账号池总 CU: {d['total_cu'] if d['total_cu'] is not None else '--'}")
print("-" * 96)
print(f"{'状态':<6} {'ID':<16} {'邮箱':<28} {'备注':<12} {'等级':<11} {'余额(CU)':>10} {'A100':^6} {'启用':^4}")
print("-" * 96)
for a in d.get("accounts", []):
    flags = ("*" if a["is_active"] else " ") + ("▶" if a["is_running"] else " ")
    cu = f"{a['cu_balance']:.2f}" if a["cu_balance"] is not None else ("失效" if not a["auth_ok"] else "--")
    a100 = "✓" if a["a100_eligible"] else "✗"
    en = "✓" if a["enabled"] else "✗"
    print(f"{flags:<6} {a['id']:<16} {a['email']:<28} {a['label'][:11]:<12} {a['tier_hint'][:10]:<11} {cu:>10} {a100:^6} {en:^4}")
PY
    ;;

  add)
    alias_val="${1:-}"
    label_val="${2:-}"
    alias_b64=$(printf '%s' "$alias_val" | base64 | tr -d '\n')
    label_b64=$(printf '%s' "$label_val" | base64 | tr -d '\n')
    start_json=$("$SSH" "ALIAS_B64='$alias_b64' LABEL_B64='$label_b64' bash -s" <<'REMOTE'
a=$(printf '%s' "$ALIAS_B64" | base64 -d)
l=$(printf '%s' "$LABEL_B64" | base64 -d)
/opt/colab-qwen/.venv/bin/python /opt/colab-qwen/accounts_manager.py auth-start --alias "$a" --label "$l"
REMOTE
)
    auth_url=$(printf '%s' "$start_json" | /usr/bin/python3 -c 'import sys,json; print(json.load(sys.stdin)["auth_url"])')
    echo "请在浏览器中登录你要添加的 Google 账号并完成授权："
    echo "$auth_url"
    open "$auth_url" 2>/dev/null || true
    echo
    printf "请粘贴授权页返回的 authorization code: "
    IFS= read -r auth_code
    if [ -z "$auth_code" ]; then
      echo "已取消：授权码为空" >&2
      exit 1
    fi
    fin_json=$(printf '%s\n' "$auth_code" | "$SSH" "ALIAS_B64='$alias_b64' LABEL_B64='$label_b64' bash -c 'a=\$(printf %s \"\$ALIAS_B64\" | base64 -d); l=\$(printf %s \"\$LABEL_B64\" | base64 -d); exec /opt/colab-qwen/.venv/bin/python /opt/colab-qwen/accounts_manager.py auth-finish --alias \"\$a\" --label \"\$l\"'")
    printf '%s\n' "$fin_json" | /usr/bin/python3 -m json.tool
    ;;

  switch)
    acc_id="${1:?用法: $0 switch <id> [--stop-first]}"
    [[ "$acc_id" =~ ^[a-z0-9_-]{1,32}$ ]] || { echo "非法账号 ID: $acc_id" >&2; exit 2; }
    extra=""
    if [ "${2:-}" = "--stop-first" ]; then
      extra="--stop-first"
    fi
    "$SSH" "$MGR switch '$acc_id' $extra" | /usr/bin/python3 -m json.tool
    ;;

  enable)
    acc_id="${1:?用法: $0 enable <id>}"
    [[ "$acc_id" =~ ^[a-z0-9_-]{1,32}$ ]] || { echo "非法账号 ID: $acc_id" >&2; exit 2; }
    "$SSH" "$MGR set '$acc_id' --enabled true" | /usr/bin/python3 -m json.tool
    ;;

  disable)
    acc_id="${1:?用法: $0 disable <id>}"
    [[ "$acc_id" =~ ^[a-z0-9_-]{1,32}$ ]] || { echo "非法账号 ID: $acc_id" >&2; exit 2; }
    "$SSH" "$MGR set '$acc_id' --enabled false" | /usr/bin/python3 -m json.tool
    ;;

  remove)
    acc_id="${1:?用法: $0 remove <id>}"
    [[ "$acc_id" =~ ^[a-z0-9_-]{1,32}$ ]] || { echo "非法账号 ID: $acc_id" >&2; exit 2; }
    "$SSH" "$MGR remove '$acc_id'" | /usr/bin/python3 -m json.tool
    ;;

  failover)
    mode="${1:?用法: $0 failover <on|off>}"
    case "$mode" in
      on|true|1) val="true" ;;
      off|false|0) val="false" ;;
      *) echo "参数须为 on 或 off" >&2; exit 2 ;;
    esac
    "$SSH" "$MGR config --auto-failover $val" | /usr/bin/python3 -m json.tool
    ;;

  min-cu)
    val="${1:?用法: $0 min-cu <数值>}"
    [[ "$val" =~ ^[0-9]+(\.[0-9]+)?$ ]] || { echo "非法数值: $val" >&2; exit 2; }
    "$SSH" "$MGR config --min-cu $val" | /usr/bin/python3 -m json.tool
    ;;

  *)
    usage
    exit 2
    ;;
esac
