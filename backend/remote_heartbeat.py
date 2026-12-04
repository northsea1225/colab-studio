#!/usr/bin/env python3
"""10-minute active kernel keeper (20 x 30s) with 45m inference idle detection."""

import datetime
import json
import os
import subprocess
import sys
import time
import urllib.request

RUN_OLLAMA = "/root/.cloudflared/run-ollama.sh"
RUN_PROXY = "/root/.cloudflared/run-sse-proxy.sh"
RUN_TUNNEL = "/root/.cloudflared/run-tunnel.sh"
OLLAMA_LOG = "/var/log/ollama.log"
STATE_PATH = "/tmp/qwen_idle_state.json"
IDLE_STOP_MINUTES = int(os.environ.get("IDLE_STOP_MINUTES", "45"))
INFER_PATHS = (
    "/v1/chat/completions",
    "/v1/completions",
    "/v1/responses",
    "/api/chat",
    "/api/generate",
    "/api/embed",
    "/api/embeddings",
)


def sh(cmd: str) -> subprocess.CompletedProcess:
    return subprocess.run(["bash", "-lc", cmd], text=True, capture_output=True)


def ollama_ok() -> bool:
    try:
        with urllib.request.urlopen("http://127.0.0.1:11435/api/tags", timeout=5) as r:
            return r.status == 200
    except Exception:
        return False


def proxy_ok() -> bool:
    try:
        with urllib.request.urlopen("http://127.0.0.1:11434/api/tags", timeout=5) as r:
            return r.status == 200
    except Exception:
        return False


def get_gpu_util() -> int:
    res = sh("nvidia-smi --query-gpu=utilization.gpu --format=csv,noheader,nounits")
    if res.returncode != 0:
        return 0
    for line in res.stdout.splitlines():
        s = line.strip()
        if s.isdigit():
            return int(s)
    return 0


def load_state() -> dict:
    if os.path.exists(STATE_PATH):
        try:
            with open(STATE_PATH, "r", encoding="utf-8") as f:
                st = json.load(f)
            if isinstance(st, dict) and "offset" in st and "last_active" in st:
                return st
        except Exception:
            pass
    offset = os.path.getsize(OLLAMA_LOG) if os.path.exists(OLLAMA_LOG) else 0
    return {"offset": offset, "last_active": time.time()}


def save_state(st: dict) -> None:
    tmp = f"{STATE_PATH}.tmp"
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        json.dump(st, f)
    os.chmod(tmp, 0o600)
    os.replace(tmp, STATE_PATH)


def count_new_inference_requests(st: dict) -> int:
    if not os.path.exists(OLLAMA_LOG):
        st["offset"] = 0
        return 0
    size = os.path.getsize(OLLAMA_LOG)
    offset = int(st.get("offset", 0))
    if size < offset:
        offset = 0
    new_reqs = 0
    if size > offset:
        with open(OLLAMA_LOG, "rb") as f:
            f.seek(offset)
            chunk = f.read(size - offset).decode("utf-8", "replace")
        for line in chunk.splitlines():
            if "POST" in line and any(p in line for p in INFER_PATHS):
                new_reqs += 1
        st["offset"] = size
    return new_reqs


def main() -> int:
    st = load_state()
    save_state(st)

    for i in range(1, 21):
        o_state = "ok"
        if not ollama_ok():
            o_state = "restarted"
            sh("tmux kill-session -t ollama 2>/dev/null || true")
            sh(f"tmux new-session -d -s ollama '{RUN_OLLAMA}'")
            time.sleep(3)

        if not proxy_ok() and os.path.exists(RUN_PROXY):
            sh("tmux kill-session -t sse-proxy 2>/dev/null || true")
            sh(f"tmux new-session -d -s sse-proxy '{RUN_PROXY}'")
            time.sleep(2)
            ts_p = datetime.datetime.now(datetime.timezone.utc).strftime("%H:%M:%SZ")
            print(f"[{ts_p}] sse_proxy restarted on :11434", flush=True)

        c_state = "ok"
        if sh("pgrep -x cloudflared").returncode != 0:
            c_state = "restarted"
            sh("tmux kill-session -t tunnel-named 2>/dev/null || true")
            sh(f"tmux new-session -d -s tunnel-named '{RUN_TUNNEL}'")
            time.sleep(3)

        now = time.time()
        new_reqs = count_new_inference_requests(st)
        gpu_util = get_gpu_util()
        if new_reqs > 0 or gpu_util >= 5:
            st["last_active"] = now
        save_state(st)

        idle_sec = max(0.0, now - float(st["last_active"]))
        idle_min = int(idle_sec // 60)
        tag = f" active(+{new_reqs})" if new_reqs > 0 else (" active(gpu)" if gpu_util >= 5 else "")
        vram = sh("nvidia-smi --query-gpu=memory.used,memory.total --format=csv,noheader").stdout.strip().replace(", ", "/")
        ts = datetime.datetime.now(datetime.timezone.utc).strftime("%H:%M:%SZ")
        print(
            f"[{ts}] hb {i}/20 ollama={o_state} cloudflared={c_state} "
            f"idle={idle_min}m/{IDLE_STOP_MINUTES}m gpu={gpu_util}% vram={vram}{tag}",
            flush=True,
        )

        if IDLE_STOP_MINUTES > 0 and idle_sec >= IDLE_STOP_MINUTES * 60 and gpu_util < 5:
            print(f"IDLE_TIMEOUT_REACHED idle={idle_min}m limit={IDLE_STOP_MINUTES}m", flush=True)
            return 0

        if i < 20:
            time.sleep(30)
    return 0


if __name__ == "__main__":
    _rc = main()
    if _rc != 0:
        sys.exit(_rc)
