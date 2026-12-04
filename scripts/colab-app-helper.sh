#!/usr/bin/env bash
# Helper backend for ~/Applications/Colab Studio.app (v3.2)
export PATH="$HOME/.local/bin:/usr/local/bin:/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin"
set -uo pipefail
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
DEFAULT_MODEL="huihui_ai/Qwen3.8-abliterated:latest"
MGR="/opt/colab-qwen/.venv/bin/python /opt/colab-qwen/accounts_manager.py"
CFG_MGR="/opt/colab-qwen/.venv/bin/python /opt/colab-qwen/config_manager.py"

cmd="${1:-status}"

clean_logs_py() {
  /usr/bin/python3 -c '
import re, sys
ansi = re.compile(r"\x1b\[[0-9;?]*[A-Za-z]|\x1b\][^\x07]*\x07|\x1b[()#][A-Za-z0-9]")
for line in sys.stdin:
    line = ansi.sub("", line).rstrip("\r\n")
    if "\r" in line:
        parts = line.split(": ", 1)
        if len(parts) == 2:
            segs = [s.strip() for s in parts[1].split("\r") if s.strip()]
            line = parts[0] + ": " + (segs[-1] if segs else "")
        else:
            segs = [s.strip() for s in line.split("\r") if s.strip()]
            line = segs[-1] if segs else ""
    if line.strip():
        print(line)
'
}

resolve_magpie_bin() {
  if [ -x "$HOME/.local/bin/magpie" ]; then
    echo "$HOME/.local/bin/magpie"
  elif command -v magpie >/dev/null 2>&1; then
    command -v magpie
  else
    echo ""
  fi
}

case "$cmd" in
  status-json)
    fast_mode=0
    if [ "${2:-}" = "--fast" ]; then
      fast_mode=1
    fi

    tmp_dir=$(mktemp -d)
    trap 'rm -rf "$tmp_dir"' EXIT

    # Job A1 & A2: Parallel public HTTPS probes (/api/ps & /api/tags)
    (
      ps_raw=$(curl -sS -m 5 -w $'\n%{http_code} %{time_total}' "$BASE_URL/api/ps" 2>/dev/null || printf '\n000 0')
      printf '%s' "$ps_raw" > "$tmp_dir/ps.raw"
    ) &
    pid_a1=$!

    (
      tags_raw=$(curl -sS -m 5 -w $'\n%{http_code} %{time_total}' "$BASE_URL/api/tags" 2>/dev/null || printf '\n000 0')
      printf '%s' "$tags_raw" > "$tmp_dir/tags.raw"
    ) &
    pid_a2=$!

    # Job B: Single SSH call to VPS controller (config + pool + journal)
    (
      if "$SSH" "FAST_MODE=$fast_mode" 'bash -s' > "$tmp_dir/ssh.out" 2>"$tmp_dir/ssh.err" <<'REMOTE'
set -u
td=$(mktemp -d)
trap 'rm -rf "$td"' EXIT

svc=$(systemctl is-active colab-qwen.service 2>/dev/null || echo inactive)
active_iso=$(systemctl show -p ActiveEnterTimestamp --value colab-qwen.service 2>/dev/null || true)
active_epoch=0
if [ -n "$active_iso" ] && [ "$active_iso" != "n/a" ]; then
  active_epoch=$(date -d "$active_iso" +%s 2>/dev/null || echo 0)
fi
now_epoch=$(date +%s)

idle_cfg=$(grep -E "^IDLE_STOP_MINUTES=" /etc/colab-qwen/config.env 2>/dev/null | tail -1 | cut -d= -f2 || true)
ctx_cfg=$(grep -E "^OLLAMA_CONTEXT_LENGTH=" /etc/colab-qwen/config.env 2>/dev/null | tail -1 | cut -d= -f2 || true)
par_cfg=$(grep -E "^OLLAMA_NUM_PARALLEL=" /etc/colab-qwen/config.env 2>/dev/null | tail -1 | cut -d= -f2 || true)
gpu_cfg=$(grep -E "^GPU_TYPE=" /etc/colab-qwen/config.env 2>/dev/null | tail -1 | cut -d= -f2 || true)
hm_cfg=$(grep -E "^HIGH_MEM=" /etc/colab-qwen/config.env 2>/dev/null | tail -1 | cut -d= -f2 || true)
model_cfg=$(grep -E "^MODEL_NAME=" /etc/colab-qwen/config.env 2>/dev/null | tail -1 | cut -d= -f2 || true)

if [ -f /opt/colab-qwen/config_manager.py ]; then
  /opt/colab-qwen/.venv/bin/python /opt/colab-qwen/config_manager.py get >"$td/cfg.json" 2>/dev/null || true
fi

if [ -f /opt/colab-qwen/accounts_manager.py ]; then
  if [ "${FAST_MODE:-0}" -eq 0 ]; then
    /opt/colab-qwen/.venv/bin/python /opt/colab-qwen/accounts_manager.py list --live >"$td/pool.json" 2>"$td/pool.err" || true
  else
    /opt/colab-qwen/.venv/bin/python /opt/colab-qwen/accounts_manager.py list >"$td/pool.json" 2>"$td/pool.err" || true
  fi
fi

journalctl -u colab-qwen.service -n 200 --no-pager -a -o short-iso >"$td/journal.out" 2>/dev/null || true

printf '__META_START__\n'
printf 'SVC=%s\n' "$svc"
printf 'ACTIVE_EPOCH=%s\n' "${active_epoch:-0}"
printf 'NOW_EPOCH=%s\n' "$now_epoch"
printf 'IDLE_CFG=%s\n' "${idle_cfg:-45}"
printf 'CTX_CFG=%s\n' "${ctx_cfg:-262144}"
printf 'PAR_CFG=%s\n' "${par_cfg:-1}"
printf 'GPU_CFG=%s\n' "${gpu_cfg:-A100}"
printf 'HM_CFG=%s\n' "${hm_cfg:-0}"
printf 'MODEL_CFG=%s\n' "${model_cfg:-huihui_ai/Qwen3.8-abliterated:latest}"
printf 'FAST_MODE=%s\n' "${FAST_MODE:-0}"
printf '__CFG_START__\n'
cat "$td/cfg.json" 2>/dev/null || true
printf '__POOL_START__\n'
cat "$td/pool.json" 2>/dev/null || true
printf '__JOURNAL_START__\n'
cat "$td/journal.out" 2>/dev/null || true
printf '__END__\n'
REMOTE
      then
        echo 0 > "$tmp_dir/ssh.rc"
      else
        echo $? > "$tmp_dir/ssh.rc"
      fi
    ) &
    pid_b=$!

    wait "$pid_a1" 2>/dev/null || true
    wait "$pid_a2" 2>/dev/null || true
    wait "$pid_b" 2>/dev/null || true

    TMP_DIR="$tmp_dir" FAST_MODE="$fast_mode" DEFAULT_MODEL="$DEFAULT_MODEL" VPS_LABEL="$VPS_LABEL" /usr/bin/python3 - <<'PY'
import datetime
import json
import os
import re
import time

tmp_dir = os.environ["TMP_DIR"]
fast_mode = os.environ.get("FAST_MODE", "0") == "1"
default_model = os.environ.get("DEFAULT_MODEL", "huihui_ai/Qwen3.8-abliterated:latest")


def read_file(path):
    try:
        with open(path, "r", encoding="utf-8", errors="replace") as f:
            return f.read()
    except Exception:
        return ""


def parse_curl(raw):
    lines = raw.splitlines()
    if not lines:
        return 0, 0, ""
    meta = lines[-1].strip().split()
    code = int(meta[0]) if len(meta) >= 1 and meta[0].isdigit() else 0
    try:
        ms = int(round(float(meta[1]) * 1000)) if len(meta) >= 2 else 0
    except Exception:
        ms = 0
    body = "\n".join(lines[:-1]).strip()
    return code, ms, body


def clean_journal_lines(text):
    ansi = re.compile(r"\x1b\[[0-9;?]*[A-Za-z]|\x1b\][^\x07]*\x07|\x1b[()#][A-Za-z0-9]")
    out = []
    for line in text.splitlines():
        line = ansi.sub("", line).rstrip("\r\n")
        if "\r" in line:
            parts = line.split(": ", 1)
            if len(parts) == 2:
                segs = [s.strip() for s in parts[1].split("\r") if s.strip()]
                line = parts[0] + ": " + (segs[-1] if segs else "")
            else:
                segs = [s.strip() for s in line.split("\r") if s.strip()]
                line = segs[-1] if segs else ""
        if line.strip():
            out.append(line)
    return out


def line_epoch(line):
    m = re.match(r"^(\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:[+-]\d{2}:?\d{2}|Z)?)\s", line)
    if not m:
        return None
    ts = m.group(1)
    if re.search(r"[+-]\d{4}$", ts):
        ts = ts[:-2] + ":" + ts[-2:]
    try:
        return int(datetime.datetime.fromisoformat(ts).timestamp())
    except Exception:
        return None


def norm_model_info(m, is_ps=False):
    d = m.get("details") or {}
    return {
        "name": m.get("name") or "",
        "parameter_size": d.get("parameter_size"),
        "quantization": d.get("quantization_level"),
        "context_length": m.get("context_length") if is_ps else None,
        "runner": m.get("runner") if is_ps else None,
        "vram_bytes": (m.get("size_vram") or m.get("size")) if is_ps else m.get("size"),
    }


def model_eq(a, b):
    if not a or not b:
        return False
    ab = a[:-7] if a.endswith(":latest") else a
    bb = b[:-7] if b.endswith(":latest") else b
    return a == b or ab == bb


ps_code, ps_ms, ps_body = parse_curl(read_file(os.path.join(tmp_dir, "ps.raw")))
tags_code, tags_ms, tags_body = parse_curl(read_file(os.path.join(tmp_dir, "tags.raw")))

loaded_models = []
installed_models = []
if ps_code == 200 and ps_body:
    try:
        pj = json.loads(ps_body)
        if "models" in pj:
            loaded_models = [norm_model_info(m, True) for m in (pj.get("models") or []) if m.get("name")]
    except Exception:
        pass
if tags_code == 200 and tags_body:
    try:
        tj = json.loads(tags_body)
        if "models" in tj:
            installed_models = [norm_model_info(m, False) for m in (tj.get("models") or []) if m.get("name")]
    except Exception:
        pass

ssh_rc_str = read_file(os.path.join(tmp_dir, "ssh.rc")).strip()
ssh_rc = int(ssh_rc_str) if ssh_rc_str.isdigit() else 1
ssh_out = read_file(os.path.join(tmp_dir, "ssh.out"))
ssh_err = read_file(os.path.join(tmp_dir, "ssh.err")).strip()

if ssh_rc != 0 or "__META_START__" not in ssh_out:
    public_api = {
        "reachable": bool((ps_code == 200 and "models" in ps_body) or (tags_code == 200 and "models" in tags_body)),
        "http_code": ps_code if ps_code else tags_code,
        "latency_ms": ps_ms if ps_code == 200 else (tags_ms or ps_ms),
        "model_name": (loaded_models[0]["name"] if loaded_models else (installed_models[0]["name"] if installed_models else default_model)),
        "parameter_size": (loaded_models[0]["parameter_size"] if loaded_models else (installed_models[0]["parameter_size"] if installed_models else "--")) or "--",
        "quantization": (loaded_models[0]["quantization"] if loaded_models else (installed_models[0]["quantization"] if installed_models else "--")) or "--",
        "context_length": loaded_models[0]["context_length"] if loaded_models else None,
        "runner": loaded_models[0]["runner"] if loaded_models else None,
        "vram_bytes": loaded_models[0]["vram_bytes"] if loaded_models else None,
        "loaded_models": loaded_models,
        "installed_models": installed_models,
    }
    payload = {
        "state": "error",
        "error": f"无法连接 {os.environ.get('VPS_LABEL', 'vps-controller')}（{ssh_err or 'SSH 连接失败'}）",
        "checked_at": int(time.time()),
        "fast_mode": fast_mode,
        "service": {
            "active": "unknown",
            "uptime_seconds": 0,
            "idle_limit_min": 45,
            "context_length": 262144,
            "num_parallel": 1,
        },
        "config": None,
        "gpu_profiles": None,
        "catalog": None,
        "public_api": public_api,
        "colab": {
            "cu_fetched": False,
            "cu_balance": None,
            "usage_rate": None,
            "active_assignments": None,
            "session_id": None,
            "hardware": None,
            "shape": None,
            "account_id": None,
            "account_email": None,
            "account_label": None,
            "tier_hint": None,
            "eligible_gpus": None,
            "a100_eligible": None,
        },
        "account_pool": None,
        "heartbeat": None,
        "boot": None,
        "last_stop": None,
        "logs": [],
    }
    print(json.dumps(payload, ensure_ascii=False))
    raise SystemExit(0)


def between(text, start_mark, end_mark):
    if start_mark not in text:
        return ""
    part = text.split(start_mark, 1)[1]
    if end_mark in part:
        part = part.split(end_mark, 1)[0]
    return part.strip("\n")


meta_raw = between(ssh_out, "__META_START__", "__CFG_START__")
cfg_raw = between(ssh_out, "__CFG_START__", "__POOL_START__")
pool_raw = between(ssh_out, "__POOL_START__", "__JOURNAL_START__")
journal_raw = between(ssh_out, "__JOURNAL_START__", "__END__")

meta = {}
for line in meta_raw.splitlines():
    if "=" in line:
        k, v = line.split("=", 1)
        meta[k.strip()] = v.strip()

svc_active = meta.get("SVC", "inactive")
active_epoch = int(meta.get("ACTIVE_EPOCH", "0") or 0)
now_epoch = int(meta.get("NOW_EPOCH", str(int(time.time()))) or int(time.time()))
idle_cfg = int(meta.get("IDLE_CFG", "45") or 45)
ctx_cfg = int(meta.get("CTX_CFG", "262144") or 262144)
par_cfg = int(meta.get("PAR_CFG", "1") or 1)
gpu_cfg = meta.get("GPU_CFG", "A100").upper() or "A100"
hm_cfg = meta.get("HM_CFG", "0").lower() in ("1", "true", "yes", "on")
model_cfg = meta.get("MODEL_CFG", default_model) or default_model
uptime_seconds = max(0, now_epoch - active_epoch) if (svc_active == "active" and active_epoch > 0) else 0

runtime_config = {
    "gpu_type": gpu_cfg,
    "high_mem": hm_cfg,
    "model_name": model_cfg,
    "context_length": ctx_cfg,
    "num_parallel": par_cfg,
    "idle_stop_minutes": idle_cfg,
}
gpu_profiles = None
catalog = None
if cfg_raw:
    try:
        cj = json.loads(cfg_raw)
        if cj.get("ok"):
            if isinstance(cj.get("config"), dict):
                runtime_config = cj["config"]
                gpu_cfg = runtime_config.get("gpu_type", gpu_cfg)
                model_cfg = runtime_config.get("model_name", model_cfg)
                ctx_cfg = int(runtime_config.get("context_length", ctx_cfg))
                par_cfg = int(runtime_config.get("num_parallel", par_cfg))
                idle_cfg = int(runtime_config.get("idle_stop_minutes", idle_cfg))
            gpu_profiles = cj.get("gpu_profiles")
            catalog = cj.get("catalog")
    except Exception:
        pass

active_model = None
if loaded_models:
    active_model = next((m for m in loaded_models if model_eq(m["name"], model_cfg)), loaded_models[0])
elif installed_models:
    active_model = next((m for m in installed_models if model_eq(m["name"], model_cfg)), installed_models[0])

endpoint_reachable = bool((ps_code == 200 and "models" in ps_body) or (tags_code == 200 and "models" in tags_body))
public_api = {
    "reachable": endpoint_reachable,
    "http_code": ps_code if ps_code == 200 else (tags_code or ps_code),
    "latency_ms": ps_ms if (ps_code == 200 and loaded_models) else (tags_ms or ps_ms),
    "model_name": (active_model["name"] if active_model else model_cfg),
    "parameter_size": (active_model.get("parameter_size") if active_model else None) or "--",
    "quantization": (active_model.get("quantization") if active_model else None) or "--",
    "context_length": (active_model.get("context_length") if active_model else None) or (ctx_cfg if endpoint_reachable else None),
    "runner": active_model.get("runner") if active_model else None,
    "vram_bytes": active_model.get("vram_bytes") if active_model else None,
    "loaded_models": loaded_models,
    "installed_models": installed_models,
}

colab = {
    "cu_fetched": False,
    "cu_balance": None,
    "usage_rate": None,
    "active_assignments": None,
    "session_id": None,
    "hardware": None,
    "shape": None,
    "account_id": None,
    "account_email": None,
    "account_label": None,
    "tier_hint": None,
    "eligible_gpus": None,
    "a100_eligible": None,
}

account_pool = None
if pool_raw:
    try:
        account_pool = json.loads(pool_raw)
        accs = account_pool.get("accounts") or []
        target_id = account_pool.get("running_account") or account_pool.get("active")
        sel = next((a for a in accs if a.get("id") == target_id), None) or next((a for a in accs if a.get("is_active")), None)
        if sel:
            colab["account_id"] = sel.get("id")
            colab["account_email"] = sel.get("email")
            colab["account_label"] = sel.get("label")
            colab["tier_hint"] = sel.get("tier_hint")
            colab["eligible_gpus"] = sel.get("eligible_gpus")
            colab["a100_eligible"] = sel.get("a100_eligible")
            if sel.get("cu_fetched"):
                colab["cu_fetched"] = True
                colab["cu_balance"] = sel.get("cu_balance")
                colab["usage_rate"] = sel.get("usage_rate")
                colab["active_assignments"] = sel.get("active_assignments")
                colab["session_id"] = sel.get("session_id")
                colab["hardware"] = sel.get("hardware")
                colab["shape"] = sel.get("shape")
    except Exception:
        account_pool = None

all_logs = clean_journal_lines(journal_raw)[-160:]
session_lines = []
if svc_active in ("active", "activating") and active_epoch > 0:
    cutoff = active_epoch - 5
    for ln in all_logs:
        ep = line_epoch(ln)
        if ep is None or ep >= cutoff:
            session_lines.append(ln)

logs = (session_lines if session_lines else all_logs)[-120:]

heartbeat = None
hb_epoch = None
hb_re = re.compile(
    r"\[([0-9:]+Z)\]\s+hb\s+(\d+/\d+)\s+ollama=(\w+)\s+cloudflared=(\w+)\s+idle=(\d+)m/(\d+)m\s+gpu=(\d+)%\s+vram=(\d+)\s*MiB/(\d+)\s*MiB(?:\s+active\(([^)]*)\))?"
)
for ln in reversed(session_lines):
    m = hb_re.search(ln)
    if m:
        hb_epoch = line_epoch(ln)
        heartbeat = {
            "timestamp_utc": m.group(1),
            "step": m.group(2),
            "ollama_ok": m.group(3).lower() == "ok",
            "cloudflared_ok": m.group(4).lower() == "ok",
            "idle_min": int(m.group(5)),
            "idle_limit_min": int(m.group(6)),
            "gpu_pct": int(m.group(7)),
            "vram_used_mib": int(m.group(8)),
            "vram_total_mib": int(m.group(9)),
            "busy": bool(m.group(10)) or int(m.group(7)) >= 20,
            "busy_reason": m.group(10) or "",
            "raw": ln,
        }
        break

last_stop = None
if svc_active not in ("active", "activating"):
    last_start_idx = 0
    for idx, ln in enumerate(all_logs):
        if re.search(r"(Starting|Started) colab-qwen\.service", ln):
            last_start_idx = idx
    stop_scope = all_logs[last_start_idx:]
    stop_patterns = [
        (r"Idle timeout reached", "idle", "因闲置 {idle} 分钟自动停机"),
        (r"Remaining CU .* below safe", "cu_low", "因 CU 余额低于安全线而停止"),
        (r"Account selection failed", "no_account", "无符合所选显卡条件的可用账号"),
        (r"WRONG_GPU", "wrong_gpu", "分配到的 GPU 与期望不符已自动退还"),
        (r"Signal 15 received|Signal 2 received", "manual", "手动停止"),
        (r"Traceback \(most recent call last\)|Failed with result", "crash", "异常退出（可在日志查看详情）"),
    ]
    for ln in reversed(stop_scope):
        hit = None
        for pat, reason, label in stop_patterns:
            if re.search(pat, ln):
                hit = (reason, label.format(idle=idle_cfg))
                break
        if hit:
            ep = line_epoch(ln)
            at_local = datetime.datetime.fromtimestamp(ep).strftime("%m-%d %H:%M") if ep else None
            last_stop = {"reason": hit[0], "label": hit[1], "at_local": at_local}
            break
    if last_stop is None:
        for ln in reversed(stop_scope):
            if re.search(r"Stopped colab-qwen\.service", ln):
                ep = line_epoch(ln)
                at_local = datetime.datetime.fromtimestamp(ep).strftime("%m-%d %H:%M") if ep else None
                last_stop = {"reason": "stopped", "label": "服务已停止", "at_local": at_local}
                break

hb_recent = (
    heartbeat is not None
    and heartbeat["ollama_ok"]
    and heartbeat["cloudflared_ok"]
    and (hb_epoch is None or abs(now_epoch - hb_epoch) <= 120)
)

if public_api["reachable"]:
    state = "running"
elif svc_active in ("active", "activating"):
    state = "running" if hb_recent else "starting"
else:
    state = "stopped"

boot = None
if state in ("starting", "running"):
    ctx_k = f"{ctx_cfg // 1024}K"
    stage = 1
    detail = f"正在连接 Google Colab 并申请 {gpu_cfg}..."
    stage_labels = {
        1: f"申请 {gpu_cfg} 节点",
        2: "拉取 / 校验模型",
        3: f"加载 {ctx_k} 显存",
        4: "建立 Cloudflare 隧道",
        5: "公网端点就绪",
    }
    for ln in session_lines:
        body = ln.split(": ", 1)[1] if ": " in ln else ln
        if re.search(r"Verified public endpoint", body, re.I):
            if 5 >= stage:
                stage = 5
                detail = body
        elif re.search(r"Starting cloudflared|BOOTSTRAP_OK", body, re.I):
            if 4 >= stage:
                stage = 4
                detail = body
        elif re.search(r"Loading |OLLAMA_CONTEXT_LENGTH|LOADED_CTX|LOADED_PARTIAL_GPU|llamacpp", body, re.I):
            if 3 >= stage:
                stage = 3
                detail = body
        elif re.search(r"pulling|verifying sha256|downloading|writing manifest|ollama pull|Pulling |success\b", body, re.I):
            if 2 >= stage:
                stage = 2
                detail = body
        elif re.search(r"Assign|session|controller|Provisioning|starting|Auto-failover|Selected Colab account", body, re.I):
            if stage == 1:
                detail = body
    if state == "running":
        stage = 5
    boot = {
        "stage": stage,
        "stage_label": stage_labels[stage],
        "detail": detail[:220],
    }

payload = {
    "state": state,
    "error": "",
    "checked_at": int(time.time()),
    "fast_mode": fast_mode,
    "service": {
        "active": svc_active,
        "uptime_seconds": uptime_seconds,
        "idle_limit_min": idle_cfg,
        "context_length": ctx_cfg,
        "num_parallel": par_cfg,
    },
    "config": runtime_config,
    "gpu_profiles": gpu_profiles,
    "catalog": catalog,
    "public_api": public_api,
    "colab": colab,
    "account_pool": account_pool,
    "heartbeat": heartbeat,
    "boot": boot,
    "last_stop": last_stop,
    "logs": logs,
}
print(json.dumps(payload, ensure_ascii=False))
PY
    ;;

  config-get)
    "$SSH" "$CFG_MGR get"
    ;;

  config-set)
    shift
    ARGS_JSON=$(/usr/bin/python3 - "$@" <<'PY'
import json, sys
out = []
i = 1
argv = sys.argv
while i < len(argv):
    a = argv[i]
    if a in ("--gpu", "--high-mem", "--model", "--ctx", "--parallel", "--idle") and i + 1 < len(argv):
        out.extend([a, argv[i + 1]])
        i += 2
    else:
        i += 1
print(json.dumps(out))
PY
)
    ARGS_B64=$(printf '%s' "$ARGS_JSON" | base64 | tr -d '\n')
    "$SSH" "ARGS_B64='$ARGS_B64' bash -s" <<'REMOTE'
/opt/colab-qwen/.venv/bin/python - <<'PY'
import base64, json, os, subprocess, sys
args = json.loads(base64.b64decode(os.environ["ARGS_B64"]).decode("utf-8"))
p = subprocess.run(["/opt/colab-qwen/.venv/bin/python", "/opt/colab-qwen/config_manager.py", "set"] + args)
sys.exit(p.returncode)
PY
REMOTE
    ;;

  catalog-add)
    shift
    ARGS_JSON=$(/usr/bin/python3 - "$@" <<'PY'
import json, sys
out = []
i = 1
argv = sys.argv
while i < len(argv):
    a = argv[i]
    if a in ("--model", "--label", "--category", "--size-gb", "--min-gpu", "--ctx", "--notes") and i + 1 < len(argv):
        out.extend([a, argv[i + 1]])
        i += 2
    else:
        i += 1
print(json.dumps(out))
PY
)
    ARGS_B64=$(printf '%s' "$ARGS_JSON" | base64 | tr -d '\n')
    "$SSH" "ARGS_B64='$ARGS_B64' bash -s" <<'REMOTE'
/opt/colab-qwen/.venv/bin/python - <<'PY'
import base64, json, os, subprocess, sys
args = json.loads(base64.b64decode(os.environ["ARGS_B64"]).decode("utf-8"))
p = subprocess.run(["/opt/colab-qwen/.venv/bin/python", "/opt/colab-qwen/config_manager.py", "catalog-add"] + args)
sys.exit(p.returncode)
PY
REMOTE
    ;;

  catalog-remove)
    model_id="${2:-}"
    MID_B64=$(printf '%s' "$model_id" | base64 | tr -d '\n')
    "$SSH" "MID_B64='$MID_B64' bash -s" <<'REMOTE'
/opt/colab-qwen/.venv/bin/python - <<'PY'
import base64, os, subprocess, sys
mid = base64.b64decode(os.environ["MID_B64"]).decode("utf-8")
p = subprocess.run(["/opt/colab-qwen/.venv/bin/python", "/opt/colab-qwen/config_manager.py", "catalog-remove", mid])
sys.exit(p.returncode)
PY
REMOTE
    ;;

  model-pull)
    model_id="${2:-}"
    if [ -z "$model_id" ]; then
      echo '{"type":"done","ok":false,"model":"","error":"缺少模型 ID"}'
      exit 2
    fi
    BASE_URL="$BASE_URL" MODEL_ID="$model_id" /usr/bin/python3 - <<'PY'
import json, os, sys, time, urllib.error, urllib.request

base = os.environ["BASE_URL"]
model = os.environ["MODEL_ID"]
payload = json.dumps({"name": model, "stream": True}).encode("utf-8")
req = urllib.request.Request(f"{base}/api/pull", data=payload, headers={"Content-Type": "application/json", "User-Agent": "ColabStudio/3.2"}, method="POST")

digests = {}
samples = []
last_status = ""
err_msg = ""
last_emit = 0.0
last_emit_status = ""


def emit(obj):
    sys.stdout.write(json.dumps(obj, ensure_ascii=False) + "\n")
    sys.stdout.flush()


try:
    with urllib.request.urlopen(req, timeout=900) as resp:
        for raw_line in resp:
            line = raw_line.decode("utf-8", errors="replace").strip()
            if not line:
                continue
            try:
                obj = json.loads(line)
            except Exception:
                continue
            if obj.get("error"):
                err_msg = str(obj["error"])
                break

            status = str(obj.get("status") or last_status or "pulling")
            last_status = status
            digest = str(obj.get("digest") or "")
            completed_layer = obj.get("completed")
            total_layer = obj.get("total")
            if digest and total_layer is not None:
                prev_c, prev_t = digests.get(digest, (0, int(total_layer)))
                new_t = max(prev_t, int(total_layer or 0))
                new_c = max(prev_c, int(completed_layer or 0))
                digests[digest] = (new_c, new_t)

            total_bytes = sum(t for _, t in digests.values())
            completed_bytes = sum(c for c, _ in digests.values())
            now = time.time()
            if total_bytes > 0:
                samples.append((now, completed_bytes))
                cutoff = now - 3.0
                while len(samples) > 2 and samples[0][0] < cutoff:
                    samples.pop(0)

            speed_mb_s = 0.0
            if len(samples) >= 2:
                dt = samples[-1][0] - samples[0][0]
                db = samples[-1][1] - samples[0][1]
                if dt > 0.2 and db >= 0:
                    speed_mb_s = round((db / dt) / 1_048_576.0, 1)

            pct = round(min(100.0, (completed_bytes / total_bytes) * 100.0), 1) if total_bytes > 0 else None
            if (now - last_emit) >= 0.35 or status != last_emit_status:
                emit({
                    "type": "progress",
                    "status": status,
                    "completed": completed_bytes,
                    "total": total_bytes,
                    "pct": pct,
                    "speed_mb_s": speed_mb_s,
                })
                last_emit = now
                last_emit_status = status
except urllib.error.HTTPError as e:
    body = e.read().decode("utf-8", errors="replace")[:200]
    err_msg = f"HTTP {e.code}: {body}"
except Exception as e:
    err_msg = str(e)

if err_msg:
    emit({"type": "done", "ok": False, "model": model, "error": err_msg})
    raise SystemExit(1)

emit({"type": "done", "ok": True, "model": model, "message": last_status or "拉取完成"})
PY
    ;;

  model-load)
    model_id="${2:-}"
    ctx_override=""
    shift 2 2>/dev/null || true
    while [ $# -gt 0 ]; do
      case "$1" in
        --ctx)
          ctx_override="${2:-}"
          shift 2 2>/dev/null || break
          ;;
        *)
          shift
          ;;
      esac
    done
    if [ -z "$model_id" ]; then
      echo '{"ok":false,"error":"缺少模型 ID"}'
      exit 2
    fi
    res_json=$(BASE_URL="$BASE_URL" MODEL_ID="$model_id" CTX_OVERRIDE="$ctx_override" /usr/bin/python3 - <<'PY'
import json, os, urllib.error, urllib.request

base = os.environ["BASE_URL"]
target = os.environ["MODEL_ID"]
ctx_raw = os.environ.get("CTX_OVERRIDE", "").strip()
ctx_val = int(ctx_raw) if ctx_raw.isdigit() and int(ctx_raw) >= 4096 else None


def model_eq(a, b):
    ab = a[:-7] if a.endswith(":latest") else a
    bb = b[:-7] if b.endswith(":latest") else b
    return a == b or ab == bb


# Unload other models currently occupying VRAM so the new model fits cleanly
try:
    with urllib.request.urlopen(urllib.request.Request(f"{base}/api/ps", headers={"User-Agent": "ColabStudio/3.2"}), timeout=6) as r:
        ps = json.loads(r.read().decode("utf-8", errors="replace"))
        for m in (ps.get("models") or []):
            mname = m.get("name") or ""
            if mname and not model_eq(mname, target):
                ureq = urllib.request.Request(
                    f"{base}/api/generate",
                    data=json.dumps({"model": mname, "keep_alive": 0}).encode("utf-8"),
                    headers={"Content-Type": "application/json", "User-Agent": "ColabStudio/3.2"},
                    method="POST",
                )
                try:
                    urllib.request.urlopen(ureq, timeout=15).read()
                except Exception:
                    pass
except Exception:
    pass

# Warm up target model in GPU VRAM via streaming (avoids Cloudflare 100s 524 on large 70B+ models)
opts = {"num_predict": 2}
if ctx_val is not None:
    opts["num_ctx"] = ctx_val

try:
    wreq = urllib.request.Request(
        f"{base}/api/generate",
        data=json.dumps({
            "model": target,
            "prompt": "hi",
            "stream": True,
            "keep_alive": "24h",
            "options": opts,
        }).encode("utf-8"),
        headers={"Content-Type": "application/json", "User-Agent": "ColabStudio/3.2"},
        method="POST",
    )
    err_stream = ""
    with urllib.request.urlopen(wreq, timeout=240) as r:
        for raw_line in r:
            s = raw_line.decode("utf-8", errors="replace").strip()
            if not s:
                continue
            try:
                chunk = json.loads(s)
            except Exception:
                continue
            if chunk.get("error"):
                err_stream = str(chunk["error"])
                break
            if chunk.get("done"):
                break
    if err_stream:
        print(json.dumps({"ok": False, "model": target, "error": err_stream}, ensure_ascii=False))
        raise SystemExit(1)

    loaded_ctx = None
    offload_pct = None
    try:
        with urllib.request.urlopen(urllib.request.Request(f"{base}/api/ps", headers={"User-Agent": "ColabStudio/3.2"}), timeout=8) as r:
            ps2 = json.loads(r.read().decode("utf-8", errors="replace"))
            for m in (ps2.get("models") or []):
                if model_eq(m.get("name") or "", target):
                    loaded_ctx = m.get("context_length")
                    sz = int(m.get("size") or 0)
                    vram = int(m.get("size_vram") or 0)
                    if sz > 0:
                        offload_pct = min(100, max(0, int(round(vram / sz * 100))))
                    break
    except Exception:
        pass

    print(json.dumps({
        "ok": True,
        "model": target,
        "message": f"已加载 {target} 到显存",
        "context_length": loaded_ctx,
        "gpu_offload_pct": offload_pct,
    }, ensure_ascii=False))
except urllib.error.HTTPError as e:
    body = e.read().decode("utf-8", errors="replace")[:200]
    print(json.dumps({"ok": False, "model": target, "error": f"HTTP {e.code}: {body}"}, ensure_ascii=False))
    raise SystemExit(1)
except Exception as e:
    print(json.dumps({"ok": False, "model": target, "error": str(e)}, ensure_ascii=False))
    raise SystemExit(1)
PY
)
    rc=$?
    if [ "$rc" -eq 0 ]; then
      MID_B64=$(printf '%s' "$model_id" | base64 | tr -d '\n')
      "$SSH" "MID_B64='$MID_B64' bash -s" >/dev/null 2>&1 <<'REMOTE' || true
/opt/colab-qwen/.venv/bin/python - <<'PY'
import base64, os, subprocess
mid = base64.b64decode(os.environ["MID_B64"]).decode("utf-8")
subprocess.run(["/opt/colab-qwen/.venv/bin/python", "/opt/colab-qwen/config_manager.py", "set", "--model", mid])
PY
REMOTE
    fi
    printf '%s\n' "$res_json"
    exit "$rc"
    ;;

  model-unload)
    model_id="${2:-}"
    if [ -z "$model_id" ]; then
      echo '{"ok":false,"error":"缺少模型 ID"}'
      exit 2
    fi
    BASE_URL="$BASE_URL" MODEL_ID="$model_id" /usr/bin/python3 - <<'PY'
import json, os, urllib.request
base = os.environ["BASE_URL"]
model = os.environ["MODEL_ID"]
req = urllib.request.Request(
    f"{base}/api/generate",
    data=json.dumps({"model": model, "keep_alive": 0}).encode("utf-8"),
    headers={"Content-Type": "application/json", "User-Agent": "ColabStudio/3.2"},
    method="POST",
)
try:
    with urllib.request.urlopen(req, timeout=20) as r:
        r.read()
    print(json.dumps({"ok": True, "model": model, "message": f"已从显存卸载 {model}"}, ensure_ascii=False))
except Exception as e:
    print(json.dumps({"ok": False, "model": model, "error": str(e)}, ensure_ascii=False))
    raise SystemExit(1)
PY
    ;;

  model-delete)
    model_id="${2:-}"
    if [ -z "$model_id" ]; then
      echo '{"ok":false,"error":"缺少模型 ID"}'
      exit 2
    fi
    BASE_URL="$BASE_URL" MODEL_ID="$model_id" /usr/bin/python3 - <<'PY'
import json, os, urllib.request
base = os.environ["BASE_URL"]
model = os.environ["MODEL_ID"]
req = urllib.request.Request(
    f"{base}/api/delete",
    data=json.dumps({"name": model}).encode("utf-8"),
    headers={"Content-Type": "application/json", "User-Agent": "ColabStudio/3.2"},
    method="DELETE",
)
try:
    with urllib.request.urlopen(req, timeout=20) as r:
        r.read()
    print(json.dumps({"ok": True, "model": model, "message": f"已删除缓存模型 {model}"}, ensure_ascii=False))
except Exception as e:
    print(json.dumps({"ok": False, "model": model, "error": str(e)}, ensure_ascii=False))
    raise SystemExit(1)
PY
    ;;

  sync-magpie)
    MAGPIE_BIN=$(resolve_magpie_bin)
    if [ -z "$MAGPIE_BIN" ]; then
      echo '{"ok":false,"error":"未找到 magpie CLI"}'
      exit 1
    fi
    cfg_model=$("$SSH" 'grep -E "^MODEL_NAME=" /etc/colab-qwen/config.env 2>/dev/null | tail -1 | cut -d= -f2' 2>/dev/null || echo "$DEFAULT_MODEL")
    BASE_URL="$BASE_URL" CFG_MODEL="${cfg_model:-$DEFAULT_MODEL}" MAGPIE_BIN="$MAGPIE_BIN" /usr/bin/python3 - <<'PY'
import json, os, subprocess, urllib.request

base = os.environ["BASE_URL"]
cfg_model = os.environ["CFG_MODEL"].strip()
magpie = os.environ["MAGPIE_BIN"]

models = []
live_ok = False
try:
    with urllib.request.urlopen(urllib.request.Request(f"{base}/api/tags", headers={"User-Agent": "ColabStudio/3.2"}), timeout=5) as r:
        if r.status == 200:
            tj = json.loads(r.read().decode("utf-8", errors="replace"))
            models = [m.get("name") for m in (tj.get("models") or []) if m.get("name")]
            live_ok = True
except Exception:
    pass

if not models:
    models = [cfg_model]
elif cfg_model and not any((m == cfg_model or m.removesuffix(":latest") == cfg_model.removesuffix(":latest")) for m in models):
    models.insert(0, cfg_model)

errs = []
if live_ok:
    r_ref = subprocess.run([magpie, "provider", "refresh", "colab-qwen"], text=True, capture_output=True, timeout=20)
    if r_ref.returncode != 0:
        errs.append(r_ref.stderr.strip() or r_ref.stdout.strip())

r_mod = subprocess.run([magpie, "provider", "models", "colab-qwen"] + models, text=True, capture_output=True, timeout=20)
if r_mod.returncode != 0:
    print(json.dumps({"ok": False, "models": models, "error": r_mod.stderr.strip() or r_mod.stdout.strip()}, ensure_ascii=False))
    raise SystemExit(1)

r_sync = subprocess.run([magpie, "sync"], text=True, capture_output=True, timeout=20)
if r_sync.returncode != 0:
    print(json.dumps({"ok": False, "models": models, "error": r_sync.stderr.strip() or r_sync.stdout.strip()}, ensure_ascii=False))
    raise SystemExit(1)

print(json.dumps({
    "ok": True,
    "models": models,
    "message": f"已同步 {len(models)} 个模型到 Magpie & Codex 目录",
}, ensure_ascii=False))
PY
    ;;

  accounts-json)
    "$SSH" "$MGR list --live"
    ;;

  account-auth-start)
    label_val="${2:-}"
    label_b64=$(printf '%s' "$label_val" | base64 | tr -d '\n')
    "$SSH" "LABEL_B64='$label_b64' bash -s" <<'REMOTE'
l=$(printf '%s' "$LABEL_B64" | base64 -d)
/opt/colab-qwen/.venv/bin/python /opt/colab-qwen/accounts_manager.py auth-start --label "$l"
REMOTE
    ;;

  account-auth-finish)
    alias_val="${2:-}"
    label_val="${3:-}"
    activate_flag=""
    if [ "${4:-}" = "--activate" ]; then
      activate_flag="--activate"
    fi
    alias_b64=$(printf '%s' "$alias_val" | base64 | tr -d '\n')
    label_b64=$(printf '%s' "$label_val" | base64 | tr -d '\n')
    "$SSH" "ALIAS_B64='$alias_b64' LABEL_B64='$label_b64' ACTIVATE='$activate_flag' bash -c 'a=\$(printf %s \"\$ALIAS_B64\" | base64 -d); l=\$(printf %s \"\$LABEL_B64\" | base64 -d); exec /opt/colab-qwen/.venv/bin/python /opt/colab-qwen/accounts_manager.py auth-finish --alias \"\$a\" --label \"\$l\" \$ACTIVATE'"
    ;;

  account-switch)
    acc_id="${2:-}"
    [[ "$acc_id" =~ ^[a-z0-9_-]{1,32}$ ]] || { echo '{"ok":false,"error":"BAD_ID","message":"非法账号 ID"}'; exit 2; }
    stop_flag=""
    if [ "${3:-}" = "--stop-first" ]; then
      stop_flag="--stop-first"
    fi
    "$SSH" "$MGR switch '$acc_id' $stop_flag"
    ;;

  account-toggle)
    acc_id="${2:-}"
    enabled_val="${3:-}"
    [[ "$acc_id" =~ ^[a-z0-9_-]{1,32}$ ]] || { echo '{"ok":false,"error":"非法账号 ID"}'; exit 2; }
    [[ "$enabled_val" =~ ^(true|false)$ ]] || { echo '{"ok":false,"error":"参数须为 true 或 false"}'; exit 2; }
    "$SSH" "$MGR set '$acc_id' --enabled $enabled_val"
    ;;

  account-update)
    acc_id="${2:-}"
    [[ "$acc_id" =~ ^[a-z0-9_-]{1,32}$ ]] || { echo '{"ok":false,"error":"非法账号 ID"}'; exit 2; }
    shift 2
    ARGS_JSON=$(/usr/bin/python3 - "$acc_id" "$@" <<'PY'
import json, sys
out = [sys.argv[1]]
i = 2
argv = sys.argv
while i < len(argv):
    a = argv[i]
    if a in ("--label", "--priority", "--min-cu") and i + 1 < len(argv):
        out.extend([a, argv[i + 1]])
        i += 2
    else:
        i += 1
print(json.dumps(out))
PY
)
    ARGS_B64=$(printf '%s' "$ARGS_JSON" | base64 | tr -d '\n')
    "$SSH" "ARGS_B64='$ARGS_B64' bash -s" <<'REMOTE'
/opt/colab-qwen/.venv/bin/python - <<'PY'
import base64, json, os, subprocess, sys
args = json.loads(base64.b64decode(os.environ["ARGS_B64"]).decode("utf-8"))
p = subprocess.run(["/opt/colab-qwen/.venv/bin/python", "/opt/colab-qwen/accounts_manager.py", "set"] + args)
sys.exit(p.returncode)
PY
REMOTE
    ;;

  account-remove)
    acc_id="${2:-}"
    [[ "$acc_id" =~ ^[a-z0-9_-]{1,32}$ ]] || { echo '{"ok":false,"error":"非法账号 ID"}'; exit 2; }
    "$SSH" "$MGR remove '$acc_id'"
    ;;

  pool-config)
    shift
    af_flag=""
    mc_flag=""
    while [ $# -gt 0 ]; do
      case "$1" in
        --auto-failover)
          [[ "${2:-}" =~ ^(true|false)$ ]] || { echo '{"ok":false,"error":"invalid auto-failover"}'; exit 2; }
          af_flag="--auto-failover ${2}"
          shift 2
          ;;
        --min-cu)
          [[ "${2:-}" =~ ^[0-9]+(\.[0-9]+)?$ ]] || { echo '{"ok":false,"error":"invalid min-cu"}'; exit 2; }
          mc_flag="--min-cu ${2}"
          shift 2
          ;;
        *)
          shift
          ;;
      esac
    done
    "$SSH" "$MGR config $af_flag $mc_flag"
    ;;

  status)
    pub_ok=0
    if resp=$(curl -sS -m 5 "$BASE_URL/api/tags" 2>/dev/null) && echo "$resp" | grep -q '"models"'; then
      pub_ok=1
    fi

    remote_info=$("$SSH" '
      svc=$(systemctl is-active colab-qwen.service 2>/dev/null || echo inactive)
      idle_cfg=$(grep -E "^IDLE_STOP_MINUTES=" /etc/colab-qwen/config.env 2>/dev/null | tail -1 | cut -d= -f2 || echo 45)
      gpu_cfg=$(grep -E "^GPU_TYPE=" /etc/colab-qwen/config.env 2>/dev/null | tail -1 | cut -d= -f2 || echo A100)
      model_cfg=$(grep -E "^MODEL_NAME=" /etc/colab-qwen/config.env 2>/dev/null | tail -1 | cut -d= -f2 || echo huihui_ai/Qwen3.8-abliterated:latest)
      last_hb=$(journalctl -u colab-qwen.service -n 25 --no-pager -a -o cat 2>/dev/null | grep -E "hb [0-9]+/" | tail -1 || true)
      last_line=$(journalctl -u colab-qwen.service -n 5 --no-pager -a -o cat 2>/dev/null | tail -1 || true)
      export GOOGLE_APPLICATION_CREDENTIALS=/etc/colab-qwen/adc.json
      cu=$(/opt/colab-qwen/.venv/bin/colab --auth=adc usage 2>/dev/null | grep -E "Current balance|Usage rate|Active assignments" | paste -sd "; " - || true)
      printf "SVC=%s\nGPU_CFG=%s\nMODEL_CFG=%s\nIDLE_CFG=%s\nLAST_HB=%s\nLAST_LINE=%s\nCU=%s\n" "$svc" "${gpu_cfg:-A100}" "${model_cfg}" "${idle_cfg:-45}" "$last_hb" "$last_line" "$cu"
    ' 2>/dev/null || echo "SSH_ERR=1")

    if echo "$remote_info" | grep -q "SSH_ERR=1"; then
      echo "STATE=error"
      echo "ERR=无法连接 ${VPS_LABEL}"
      exit 0
    fi

    svc=$(echo "$remote_info" | sed -n 's/^SVC=//p' | head -1)
    if [ "$pub_ok" -eq 1 ]; then
      state="running"
    elif [ "$svc" = "active" ]; then
      state="starting"
    else
      state="stopped"
    fi
    echo "STATE=$state"
    echo "PUBLIC_OK=$pub_ok"
    echo "$remote_info"
    ;;

  start)
    "$SSH" 'systemctl start colab-qwen.service'
    echo "STARTED"
    ;;

  start-bg)
    "$SSH" 'systemctl start colab-qwen.service'
    BASE_URL="$BASE_URL" nohup bash -c '
      for i in $(seq 1 72); do
        if resp=$(curl -sS -m 10 "$BASE_URL/api/tags" 2>/dev/null) && echo "$resp" | grep -q "\"models\""; then
          osascript -e "display notification \"Colab Studio 模型已就绪，端点可直接调用\" with title \"Colab Studio\" sound name \"Glass\""
          exit 0
        fi
        sleep 10
      done
      osascript -e "display notification \"Colab 启动超时（>12分钟），请点开 Colab Studio 查看日志\" with title \"Colab Studio\" sound name \"Basso\""
    ' >/tmp/colab-studio-launcher.log 2>&1 </dev/null &
    echo "STARTED"
    ;;

  stop)
    "$HERE/scripts/colab-down.sh" | tail -n 12
    ;;

  logs)
    lines="${2:-160}"
    if ! [[ "$lines" =~ ^[0-9]+$ ]] || [ "$lines" -lt 1 ] || [ "$lines" -gt 500 ]; then
      lines=160
    fi
    "$SSH" "LINES_REQ=$lines" 'bash -s' <<'REMOTE_LOGS' | clean_logs_py
svc=$(systemctl is-active colab-qwen.service 2>/dev/null || echo inactive)
active_iso=$(systemctl show -p ActiveEnterTimestamp --value colab-qwen.service 2>/dev/null || true)
active_epoch=0
if [ -n "$active_iso" ] && [ "$active_iso" != "n/a" ]; then
  active_epoch=$(date -d "$active_iso" +%s 2>/dev/null || echo 0)
fi
out=""
if { [ "$svc" = "active" ] || [ "$svc" = "activating" ]; } && [ "$active_epoch" -gt 0 ] 2>/dev/null; then
  out=$(journalctl -u colab-qwen.service --since "@$((active_epoch - 5))" -n "$LINES_REQ" --no-pager -a -o short-iso 2>/dev/null || true)
fi
if [ -n "$out" ]; then
  printf '%s\n' "$out"
else
  journalctl -u colab-qwen.service -n "$LINES_REQ" --no-pager -a -o short-iso
fi
REMOTE_LOGS
    ;;

  probe)
    ps_raw=$(curl -sS -m 6 -w $'\n%{http_code} %{time_total}' "$BASE_URL/api/ps" 2>/dev/null || printf '\n000 0')
    tags_raw=$(curl -sS -m 6 -w $'\n%{http_code} %{time_total}' "$BASE_URL/api/tags" 2>/dev/null || printf '\n000 0')
    PS_RAW="$ps_raw" TAGS_RAW="$tags_raw" /usr/bin/python3 - <<'PY'
import json, os

def parse(raw):
    lines = raw.splitlines()
    if not lines:
        return 0, 0, ""
    meta = lines[-1].strip().split()
    code = int(meta[0]) if meta and meta[0].isdigit() else 0
    ms = int(round(float(meta[1]) * 1000)) if len(meta) >= 2 else 0
    return code, ms, "\n".join(lines[:-1]).strip()

ps_c, ps_ms, ps_b = parse(os.environ["PS_RAW"])
tg_c, tg_ms, tg_b = parse(os.environ["TAGS_RAW"])

res = {
    "reachable": False,
    "http_code": ps_c or tg_c,
    "latency_ms": ps_ms or tg_ms,
    "model_name": None,
    "parameter_size": None,
    "quantization": None,
    "context_length": None,
    "runner": None,
    "vram_bytes": None,
    "error": "",
}

try:
    if ps_c == 200 and ps_b:
        pj = json.loads(ps_b)
        models = pj.get("models") or []
        if "models" in pj:
            res["reachable"] = True
            res["http_code"] = 200
            res["latency_ms"] = ps_ms
        if models:
            m = models[0]
            d = m.get("details") or {}
            res.update({
                "model_name": m.get("name"),
                "parameter_size": d.get("parameter_size"),
                "quantization": d.get("quantization_level"),
                "context_length": m.get("context_length"),
                "runner": m.get("runner"),
                "vram_bytes": m.get("size_vram") or m.get("size"),
            })
    if tg_c == 200 and tg_b:
        tj = json.loads(tg_b)
        models = tj.get("models") or []
        if "models" in tj and not res["reachable"]:
            res["reachable"] = True
            res["http_code"] = 200
            res["latency_ms"] = tg_ms
        if not res["model_name"] and models:
            m = models[0]
            d = m.get("details") or {}
            res.update({
                "model_name": m.get("name"),
                "parameter_size": d.get("parameter_size"),
                "quantization": d.get("quantization_level"),
            })
except Exception as e:
    res["error"] = str(e)

if not res["reachable"] and not res["error"]:
    res["error"] = f"HTTP {res['http_code']}（端点未就绪或隧道未连通）"

print(json.dumps(res, ensure_ascii=False))
PY
    ;;

  test-chat)
    req_model="${2:-}"
    req_prompt="${3:-}"
    req_max_tokens="${4:-}"
    if [ -z "$req_model" ]; then
      req_model=$(curl -sS -m 5 "$BASE_URL/api/ps" 2>/dev/null | /usr/bin/python3 -c 'import json,sys
try:
    ms=json.load(sys.stdin).get("models") or []
    print(ms[0]["name"] if ms else "")
except Exception:
    pass')
    fi
    if [ -z "$req_model" ]; then
      req_model=$(curl -sS -m 5 "$BASE_URL/api/tags" 2>/dev/null | /usr/bin/python3 -c 'import json,sys
try:
    ms=json.load(sys.stdin).get("models") or []
    print(ms[0]["name"] if ms else "")
except Exception:
    pass')
    fi
    req_model="${req_model:-$DEFAULT_MODEL}"

    BASE_URL="$BASE_URL" MODEL_ID="$req_model" PROMPT_TEXT="$req_prompt" MAX_TOKS="$req_max_tokens" /usr/bin/python3 - <<'PY'
import json, os, time, urllib.error, urllib.request

base = os.environ["BASE_URL"]
model = os.environ["MODEL_ID"]
prompt = os.environ.get("PROMPT_TEXT", "").strip()
mt_raw = os.environ.get("MAX_TOKS", "").strip()
if mt_raw.isdigit():
    max_tokens = min(1024, max(8, int(mt_raw)))
else:
    max_tokens = 256 if prompt else 32
effective_prompt = prompt or "Reply with OK only."

payload = json.dumps({
    "model": model,
    "messages": [{"role": "user", "content": effective_prompt}],
    "max_tokens": max_tokens,
    "temperature": 0,
    "stream": True,
    "stream_options": {"include_usage": True},
}).encode("utf-8")

req = urllib.request.Request(
    f"{base}/v1/chat/completions",
    data=payload,
    headers={"Content-Type": "application/json", "User-Agent": "ColabStudio/3.2"},
    method="POST",
)

out = {
    "ok": False,
    "model": model,
    "http_code": 0,
    "latency_ms": 0,
    "ttft_ms": None,
    "output_tokens": 0,
    "tokens_per_sec": None,
    "reply": "",
    "reasoning": "",
    "error": "",
}

t0 = time.monotonic()
first_tok_t = None
reply_parts = []
reason_parts = []
usage_comp = None
chunk_count = 0

try:
    with urllib.request.urlopen(req, timeout=120) as resp:
        out["http_code"] = getattr(resp, "status", 200) or 200
        for raw_line in resp:
            line = raw_line.decode("utf-8", errors="replace").strip()
            if not line or line.startswith(":"):
                continue
            if not line.startswith("data:"):
                continue
            data_str = line[5:].strip()
            if data_str == "[DONE]":
                break
            try:
                obj = json.loads(data_str)
            except Exception:
                continue
            if obj.get("error"):
                out["error"] = str(obj["error"])
                break
            u = obj.get("usage")
            if isinstance(u, dict) and isinstance(u.get("completion_tokens"), int):
                usage_comp = int(u["completion_tokens"])
            choices = obj.get("choices") or []
            if choices:
                delta = choices[0].get("delta") or {}
                c_txt = delta.get("content") or ""
                r_txt = delta.get("reasoning") or delta.get("reasoning_content") or ""
                if c_txt or r_txt:
                    if first_tok_t is None:
                        first_tok_t = time.monotonic()
                    chunk_count += 1
                    if c_txt:
                        reply_parts.append(c_txt)
                    if r_txt:
                        reason_parts.append(r_txt)

    total_s = max(0.001, time.monotonic() - t0)
    out["latency_ms"] = int(round(total_s * 1000))
    if first_tok_t is not None:
        ttft_s = max(0.001, first_tok_t - t0)
        out["ttft_ms"] = int(round(ttft_s * 1000))
    toks = usage_comp if (usage_comp is not None and usage_comp > 0) else chunk_count
    out["output_tokens"] = toks
    if toks > 0:
        if first_tok_t is not None and toks > 1:
            gen_s = max(0.05, total_s - (first_tok_t - t0))
        else:
            gen_s = max(0.05, total_s)
        out["tokens_per_sec"] = round(toks / gen_s, 1)

    if not out["error"]:
        reply = "".join(reply_parts).strip()
        reasoning = "".join(reason_parts).strip()
        out["reply"] = reply or (reasoning if reasoning else "(empty reply)")
        out["reasoning"] = reasoning if reply else ""
        out["ok"] = True
except urllib.error.HTTPError as e:
    body = e.read().decode("utf-8", errors="replace")[:200]
    out["http_code"] = e.code
    out["latency_ms"] = int(round((time.monotonic() - t0) * 1000))
    out["error"] = f"HTTP {e.code}: {body}"
except Exception as e:
    out["latency_ms"] = int(round((time.monotonic() - t0) * 1000))
    out["error"] = str(e)

print(json.dumps(out, ensure_ascii=False))
PY
    ;;

  search-ollama)
    query="${2:-}"
    SEARCH_Q="$query" /usr/bin/python3 - <<'PY'
import html, json, os, re, urllib.parse, urllib.request

q = os.environ.get("SEARCH_Q", "").strip()
url = "https://ollama.com/search?o=popular"
if q:
    url = f"https://ollama.com/search?q={urllib.parse.quote(q)}&o=popular"

try:
    req = urllib.request.Request(url, headers={"User-Agent": "ColabStudio/3.1"})
    with urllib.request.urlopen(req, timeout=12) as r:
        raw = r.read().decode("utf-8", errors="replace")
    results = []
    seen = set()
    for li in re.findall(r'<li\s+class="border-t-\[0\.5px\] border-line[^"]*">(.*?)</li>', raw, re.S):
        m_href = re.search(r'<a href="/([^"]+)"', li)
        if not m_href:
            continue
        raw_path = m_href.group(1)
        is_official = raw_path.startswith("library/")
        mid = raw_path[8:] if is_official else raw_path
        if not mid or mid in seen:
            continue
        seen.add(mid)
        m_desc = re.search(r'<p class="mt-1 line-clamp-2[^"]*">(.*?)</p>', li, re.S)
        desc = html.unescape(re.sub(r'<[^>]+>', '', m_desc.group(1)).strip()) if m_desc else ""
        caps = [c.strip() for c in re.findall(r'bg-indigo-50[^>]*>([^<]+)<', li) if c.strip()]
        m_dl = re.search(r'title="([0-9,]+) downloads".*?<span[^>]*>([^<]+)</span>', li, re.S)
        dl = m_dl.group(2).strip() if m_dl else ""
        m_upd = re.search(r'title="Updated ([^"]+)"[^>]*>([^<]+)<', li)
        upd = m_upd.group(2).strip() if m_upd else ""
        results.append({
            "id": mid,
            "is_official": is_official,
            "description": desc,
            "capabilities": caps,
            "downloads": dl or None,
            "likes": None,
            "updated": upd or None,
        })
        if len(results) >= 30:
            break
    print(json.dumps({"ok": True, "source": "ollama", "query": q, "results": results, "error": ""}, ensure_ascii=False))
except Exception as e:
    print(json.dumps({"ok": False, "source": "ollama", "query": q, "results": [], "error": str(e)}, ensure_ascii=False))
PY
    ;;

  ollama-tags)
    model_id="${2:-}"
    if [ -z "$model_id" ]; then
      echo '{"ok":false,"source":"ollama","model":"","tags":[],"error":"缺少模型 ID"}'
      exit 0
    fi
    MODEL_ID="$model_id" /usr/bin/python3 - <<'PY'
import json, os, re, urllib.request

mid = os.environ["MODEL_ID"].strip()
path = f"library/{mid}" if "/" not in mid else mid
url = f"https://ollama.com/{path}/tags"

def infer_gpu(sz):
    if sz <= 13.5:
        return "T4"
    if sz <= 21.5:
        return "L4"
    if sz <= 37.5:
        return "A100"
    if sz <= 76.0:
        return "H100"
    return "G4"

def parse_ctx(ctx_str):
    if not ctx_str:
        return 65536, "64K"
    s = ctx_str.upper()
    if s.endswith("M"):
        val = int(float(s[:-1]) * 1024 * 1024)
        return min(val, 1048576), s
    if s.endswith("K"):
        val = int(float(s[:-1]) * 1024)
        return val, s
    return 65536, "64K"

try:
    req = urllib.request.Request(url, headers={"User-Agent": "ColabStudio/3.1"})
    with urllib.request.urlopen(req, timeout=12) as r:
        raw = r.read().decode("utf-8", errors="replace")
    pat = r'<a href="/(?:library/)?' + re.escape(mid) + r':([^"]+)" class="md:hidden[^>]*>(.*?)</a>'
    tags = []
    seen = set()
    for tag, body in re.findall(pat, raw, re.S):
        if tag in seen:
            continue
        seen.add(tag)
        txt = re.sub(r'\s+', ' ', re.sub(r'<[^>]+>', ' ', body)).strip()
        low_tag = tag.lower()
        if "cloud" in low_tag or "Cloud" in txt or "mlx" in low_tag:
            continue
        m_sz = re.search(r'(\d+(?:\.\d+)?)\s*(GB|MB)', txt)
        if not m_sz:
            continue
        num = float(m_sz.group(1))
        unit = m_sz.group(2)
        size_gb = round(num / 1024.0, 2) if unit == "MB" else round(num, 1)
        size_text = f"{m_sz.group(1)} {unit}"
        m_ctx = re.search(r'(\d+(?:\.\d+)?[KM])\s*context', txt, re.I)
        ctx_len, ctx_txt = parse_ctx(m_ctx.group(1) if m_ctx else "")
        tags.append({
            "tag": f"{mid}:{tag}",
            "short_tag": tag,
            "size_gb": size_gb,
            "size_text": size_text,
            "context_length": ctx_len,
            "context_text": ctx_txt,
            "min_gpu": infer_gpu(size_gb),
        })
        if len(tags) >= 25:
            break
    print(json.dumps({"ok": True, "source": "ollama", "model": mid, "tags": tags, "error": ""}, ensure_ascii=False))
except Exception as e:
    print(json.dumps({"ok": False, "source": "ollama", "model": mid, "tags": [], "error": str(e)}, ensure_ascii=False))
PY
    ;;

  search-hf)
    query="${2:-}"
    SEARCH_Q="$query" /usr/bin/python3 - <<'PY'
import json, os, urllib.parse, urllib.request

q = os.environ.get("SEARCH_Q", "").strip()
url = "https://huggingface.co/api/models?filter=gguf&sort=downloads&direction=-1&limit=25"
if q:
    url += "&search=" + urllib.parse.quote(q)

def fmt_num(n):
    if not isinstance(n, (int, float)):
        return None
    if n >= 1_000_000:
        return f"{n / 1_000_000:.1f}M"
    if n >= 1_000:
        return f"{n / 1_000:.1f}K"
    return str(int(n))

ALLOW_CAPS = {"vision", "image-text-to-text", "text-generation", "conversational", "audio", "multimodal", "code", "reasoning"}

try:
    req = urllib.request.Request(url, headers={"User-Agent": "ColabStudio/3.1"})
    with urllib.request.urlopen(req, timeout=12) as r:
        arr = json.loads(r.read().decode("utf-8", errors="replace"))
    results = []
    for item in arr:
        rid = item.get("id") or ""
        if not rid:
            continue
        raw_tags = item.get("tags") or []
        caps = []
        for t in raw_tags:
            tl = str(t).lower()
            if tl in ALLOW_CAPS and tl not in caps:
                caps.append("vision" if tl == "image-text-to-text" else tl)
            if len(caps) >= 4:
                break
        upd = (item.get("lastModified") or "")[:10] or None
        results.append({
            "id": rid,
            "is_official": None,
            "description": None,
            "capabilities": caps,
            "downloads": fmt_num(item.get("downloads")),
            "likes": item.get("likes"),
            "updated": upd,
        })
    print(json.dumps({"ok": True, "source": "hf", "query": q, "results": results, "error": ""}, ensure_ascii=False))
except Exception as e:
    print(json.dumps({"ok": False, "source": "hf", "query": q, "results": [], "error": str(e)}, ensure_ascii=False))
PY
    ;;

  hf-quants)
    repo_id="${2:-}"
    if [ -z "$repo_id" ]; then
      echo '{"ok":false,"source":"hf","model":"","tags":[],"error":"缺少仓库 ID"}'
      exit 0
    fi
    REPO_ID="$repo_id" /usr/bin/python3 - <<'PY'
import json, os, re, urllib.parse, urllib.request

rid = os.environ["REPO_ID"].strip()
url = f"https://huggingface.co/api/models/{urllib.parse.quote(rid, safe='/')}?blobs=true"

PRIORITY = ["Q4_K_M", "UD-Q4_K_XL", "Q4_K_S", "UD-Q4_K_M", "Q5_K_M", "Q6_K", "Q8_0", "Q4_0", "IQ4_XS", "Q3_K_M"]
QUANT_RE = re.compile(
    r'((?:UD-)?(?:IQ[1-4]_(?:XXS|XS|S|M|NL)|Q[2-8]_(?:K_(?:XL|L|M|S|XS)|0|1|K)|BF16|F16|FP16|F32|MXFP4|MXFP8|NVFP4))$',
    re.I,
)
QUANT_ANY_RE = re.compile(
    r'(?:^|[-._/])((?:UD-)?(?:IQ[1-4]_(?:XXS|XS|S|M|NL)|Q[2-8]_(?:K_(?:XL|L|M|S|XS)|0|1|K)|BF16|F16|FP16|F32|MXFP4|MXFP8|NVFP4))(?:[-._]|$)',
    re.I,
)
SPLIT_RE = re.compile(r'^(.*?)-(\d{5})-of-(\d{5})\.gguf$', re.I)

def infer_gpu(sz):
    if sz <= 13.5:
        return "T4"
    if sz <= 21.5:
        return "L4"
    if sz <= 37.5:
        return "A100"
    if sz <= 76.0:
        return "H100"
    return "G4"

try:
    req = urllib.request.Request(url, headers={"User-Agent": "ColabStudio/3.1"})
    with urllib.request.urlopen(req, timeout=12) as r:
        data = json.loads(r.read().decode("utf-8", errors="replace"))
    groups = {}
    for s in (data.get("siblings") or []):
        rf = s.get("rfilename") or ""
        low = rf.lower()
        if not low.endswith(".gguf"):
            continue
        base_name = os.path.basename(rf)
        if "mmproj" in low or "/mtp/" in low or base_name.lower().startswith("mtp-"):
            continue
        sz = int(s.get("size") or 0)
        m_sp = SPLIT_RE.match(rf)
        key = m_sp.group(1) if m_sp else rf[:-5]
        groups[key] = groups.get(key, 0) + sz

    by_quant = {}
    for prefix, total_bytes in groups.items():
        if total_bytes <= 0:
            continue
        b = os.path.basename(prefix)
        m_q = QUANT_RE.search(b) or QUANT_ANY_RE.search(b)
        quant = m_q.group(1) if m_q else b
        q_upper = quant.upper()
        sz_gb = round(total_bytes / 1_073_741_824.0, 2)
        if q_upper not in by_quant or sz_gb < by_quant[q_upper]["size_gb"]:
            by_quant[q_upper] = {
                "tag": f"hf.co/{rid}:{quant}",
                "short_tag": quant,
                "size_gb": sz_gb,
                "size_text": f"{sz_gb:.1f} GB" if sz_gb >= 1.0 else f"{int(round(sz_gb * 1024))} MB",
                "context_length": 65536,
                "context_text": "按模型默认",
                "min_gpu": infer_gpu(sz_gb),
            }

    def sort_key(item):
        qu = item["short_tag"].upper()
        rank = PRIORITY.index(qu) if qu in PRIORITY else len(PRIORITY)
        return (rank, item["size_gb"], qu)

    tags = sorted(by_quant.values(), key=sort_key)[:25]
    print(json.dumps({"ok": True, "source": "hf", "model": rid, "tags": tags, "error": ""}, ensure_ascii=False))
except Exception as e:
    print(json.dumps({"ok": False, "source": "hf", "model": rid, "tags": [], "error": str(e)}, ensure_ascii=False))
PY
    ;;

  *)
    echo "Usage: $0 {status-json [--fast]|config-get|config-set|catalog-add|catalog-remove|model-pull|model-load [--ctx N]|model-unload|model-delete|sync-magpie|search-ollama|ollama-tags|search-hf|hf-quants|accounts-json|account-auth-start|account-auth-finish|account-switch|account-toggle|account-update|account-remove|pool-config|status|start|start-bg|stop|logs [N]|probe|test-chat [model] [prompt] [max_tokens]}" >&2
    exit 2
    ;;
esac
