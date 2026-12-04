#!/usr/bin/env python3
"""Executed on the Colab VM kernel to verify requested GPU, install tools, start Ollama + SSE proxy + cloudflared."""

import json
import os
import shutil
import subprocess
import sys
import time
import urllib.request

GPU_TYPE = os.environ.get("GPU_TYPE", "A100").strip().upper() or "A100"
MODEL = os.environ.get("MODEL_NAME", "huihui_ai/Qwen3.8-abliterated:latest").strip() or "huihui_ai/Qwen3.8-abliterated:latest"
TOKEN_SRC = "/tmp/qwen-token.txt"
PROXY_SRC = "/tmp/sse_proxy.py"
TOKEN_DST_DIR = "/root/.cloudflared"
TOKEN_DST = f"{TOKEN_DST_DIR}/qwen-token.txt"
PROXY_DST = f"{TOKEN_DST_DIR}/sse_proxy.py"
OLLAMA_ADDR = "127.0.0.1:11435"
TARGET_CTX = int(os.environ.get("OLLAMA_CONTEXT_LENGTH", "262144"))
NUM_PARALLEL = int(os.environ.get("OLLAMA_NUM_PARALLEL", "1"))


def run(cmd: str, check: bool = True) -> subprocess.CompletedProcess:
    env = os.environ.copy()
    env["OLLAMA_HOST"] = OLLAMA_ADDR
    return subprocess.run(["bash", "-lc", cmd], check=check, text=True, capture_output=True, env=env)


def validate_gpu(gpu_out: str, expected: str) -> bool:
    for line in gpu_out.splitlines():
        parts = [p.strip() for p in line.split(",")]
        if len(parts) < 2:
            continue
        name = parts[0].upper()
        digits = "".join(c for c in parts[1] if c.isdigit())
        vram_mib = int(digits) if digits else 0
        if expected == "H100" and "H100" in name and vram_mib >= 70000:
            return True
        if expected == "A100" and "A100" in name and vram_mib >= 38000:
            return True
        if expected == "G4" and vram_mib >= 22000 and "T4" not in name:
            return True
        if expected == "L4" and "L4" in name and vram_mib >= 20000:
            return True
        if expected == "T4" and "T4" in name and vram_mib >= 14000:
            return True
    return False


def model_matches(name_list: list[str], target: str) -> bool:
    base = target[:-7] if target.endswith(":latest") else target
    for n in name_list:
        n_base = n[:-7] if n.endswith(":latest") else n
        if n == target or (":" not in target and n_base == base) or (target.endswith(":latest") and n_base == base):
            return True
    return False


def write_run_ollama(ctx_len: int, num_parallel: int) -> str:
    path = f"{TOKEN_DST_DIR}/run-ollama.sh"
    with open(path, "w", encoding="utf-8") as f:
        f.write(
            "#!/usr/bin/env bash\n"
            f"export OLLAMA_HOST={OLLAMA_ADDR}\n"
            "export OLLAMA_ORIGINS='*'\n"
            "export OLLAMA_KEEP_ALIVE=24h\n"
            "export OLLAMA_FLASH_ATTENTION=1\n"
            "export OLLAMA_KV_CACHE_TYPE=q8_0\n"
            f"export OLLAMA_NUM_PARALLEL=\"${{OLLAMA_NUM_PARALLEL:-{num_parallel}}}\"\n"
            f"export OLLAMA_CONTEXT_LENGTH=\"${{OLLAMA_CONTEXT_LENGTH:-{ctx_len}}}\"\n"
            "exec ollama serve >> /var/log/ollama.log 2>&1\n"
        )
    os.chmod(path, 0o700)
    return path


def write_run_sse_proxy() -> str:
    path = f"{TOKEN_DST_DIR}/run-sse-proxy.sh"
    with open(path, "w", encoding="utf-8") as f:
        f.write(
            "#!/usr/bin/env bash\n"
            "export SSE_PROXY_HOST=0.0.0.0\n"
            "export SSE_PROXY_PORT=11434\n"
            "export SSE_UPSTREAM_HOST=127.0.0.1\n"
            "export SSE_UPSTREAM_PORT=11435\n"
            "export SSE_KEEPALIVE_INTERVAL=15\n"
            f"exec python3 -u {PROXY_DST} >> /var/log/sse-proxy.log 2>&1\n"
        )
    os.chmod(path, 0o700)
    return path


def main() -> int:
    # 1. Dynamic GPU verification matching requested GPU_TYPE
    gpu_res = run("nvidia-smi --query-gpu=name,memory.total --format=csv,noheader", check=False)
    gpu_out = (gpu_res.stdout or "").strip()
    if gpu_res.returncode != 0 or not validate_gpu(gpu_out, GPU_TYPE):
        print(f"WRONG_GPU: expected={GPU_TYPE} got={gpu_out or gpu_res.stderr.strip()}")
        return 42
    print(f"GPU_OK: expected={GPU_TYPE} got={gpu_out}", flush=True)

    # 2. System dependencies: tmux, zstd, curl
    missing = [c for c in ("tmux", "zstd", "curl") if shutil.which(c) is None]
    if missing:
        print(f"Installing packages: {' '.join(missing)}", flush=True)
        run(f"apt-get update -qq && apt-get install -y -qq {' '.join(missing)}")

    if shutil.which("ollama") is None:
        print("Installing Ollama...", flush=True)
        subprocess.run(["bash", "-lc", "curl -fsSL https://ollama.com/install.sh | sh"], check=True)

    if shutil.which("cloudflared") is None:
        print("Installing cloudflared...", flush=True)
        run(
            "curl -fsSL -o /usr/local/bin/cloudflared "
            "https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-amd64 && "
            "chmod 755 /usr/local/bin/cloudflared"
        )

    # 3. Verify & place tunnel token & SSE proxy securely
    os.makedirs(TOKEN_DST_DIR, mode=0o700, exist_ok=True)
    os.chmod(TOKEN_DST_DIR, 0o700)
    if os.path.exists(TOKEN_SRC):
        raw = open(TOKEN_SRC, "rb").read().decode("utf-8-sig").strip()
        fd = os.open(TOKEN_DST, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
        with os.fdopen(fd, "w", encoding="ascii") as f:
            f.write(raw + "\n")
        os.chmod(TOKEN_DST, 0o600)
        try:
            os.remove(TOKEN_SRC)
        except OSError:
            pass
    if not os.path.exists(TOKEN_DST):
        print("ERROR: missing /root/.cloudflared/qwen-token.txt", file=sys.stderr)
        return 43
    tok = open(TOKEN_DST, "rb").read().decode("utf-8-sig").strip()
    if len(tok) < 100 or not tok.isascii():
        print("ERROR: invalid tunnel token format", file=sys.stderr)
        return 44
    fd = os.open(TOKEN_DST, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w", encoding="ascii") as f:
        f.write(tok + "\n")
    os.chmod(TOKEN_DST, 0o600)

    if os.path.exists(PROXY_SRC):
        shutil.copyfile(PROXY_SRC, PROXY_DST)
        os.chmod(PROXY_DST, 0o700)
        try:
            os.remove(PROXY_SRC)
        except OSError:
            pass
    if not os.path.exists(PROXY_DST):
        print("ERROR: missing /root/.cloudflared/sse_proxy.py", file=sys.stderr)
        return 45
    os.chmod(PROXY_DST, 0o700)

    # 4. Write launcher scripts
    write_run_ollama(TARGET_CTX, NUM_PARALLEL)
    run_sse_proxy = write_run_sse_proxy()

    run_tunnel = f"{TOKEN_DST_DIR}/run-tunnel.sh"
    with open(run_tunnel, "w", encoding="utf-8") as f:
        f.write(
            "#!/usr/bin/env bash\n"
            "set -euo pipefail\n"
            "export TUNNEL_TOKEN=\"$(tr -d '\\r\\n' < /root/.cloudflared/qwen-token.txt)\"\n"
            "exec cloudflared tunnel --no-autoupdate run >> /var/log/cloudflared.log 2>&1\n"
        )
    os.chmod(run_tunnel, 0o700)

    def ollama_up() -> bool:
        try:
            with urllib.request.urlopen(f"http://{OLLAMA_ADDR}/api/tags", timeout=3) as r:
                return r.status == 200
        except Exception:
            return False

    def start_ollama(ctx_len: int, num_parallel: int) -> None:
        script_path = write_run_ollama(ctx_len, num_parallel)
        run("tmux kill-session -t ollama 2>/dev/null || true", check=False)
        run("pkill -x ollama 2>/dev/null || true", check=False)
        time.sleep(1)
        run(f"tmux new-session -d -s ollama '{script_path}'")
        for _ in range(30):
            if ollama_up():
                return
            time.sleep(1)
        raise RuntimeError(f"Ollama failed to start on {OLLAMA_ADDR}")

    if not ollama_up():
        print(f"Starting Ollama on {OLLAMA_ADDR} (ctx={TARGET_CTX}, parallel={NUM_PARALLEL})...", flush=True)
        start_ollama(TARGET_CTX, NUM_PARALLEL)

    tags = json.loads(urllib.request.urlopen(f"http://{OLLAMA_ADDR}/api/tags", timeout=5).read())
    names = [m.get("name", "") for m in tags.get("models", [])]
    if not model_matches(names, MODEL):
        print(f"Pulling {MODEL}...", flush=True)
        pull_env = os.environ.copy()
        pull_env["OLLAMA_HOST"] = OLLAMA_ADDR
        proc = subprocess.Popen(
            ["ollama", "pull", MODEL],
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
            env=pull_env,
        )
        last_print = 0.0
        for line in proc.stdout:
            now = time.monotonic()
            if now - last_print >= 5.0 or "success" in line.lower() or "error" in line.lower():
                print(line.strip()[:120], flush=True)
                last_print = now
        rc = proc.wait()
        if rc != 0:
            raise RuntimeError(f"ollama pull exited with {rc}")

    # 7. Warm up & verify GPU fit at TARGET_CTX (fallback ladder down to 8192)
    base_model = MODEL[:-7] if MODEL.endswith(":latest") else MODEL
    existing_ps = run("ollama ps", check=False).stdout.strip()
    if base_model in existing_ps and "100% GPU" in existing_ps and str(TARGET_CTX) in existing_ps:
        print(f"Model {MODEL} already warm in GPU at {TARGET_CTX}:", flush=True)
        print(existing_ps, flush=True)
    else:
        candidates = [TARGET_CTX] + [c for c in (131072, 65536, 32768, 16384, 8192) if c < TARGET_CTX]
        loaded_ok = False
        last_partial_ctx = None
        for ctx in candidates:
            print(f"Loading {MODEL} with OLLAMA_CONTEXT_LENGTH={ctx} OLLAMA_NUM_PARALLEL={NUM_PARALLEL}...", flush=True)
            start_ollama(ctx, NUM_PARALLEL)
            try:
                req = urllib.request.Request(
                    f"http://{OLLAMA_ADDR}/api/generate",
                    data=json.dumps({
                        "model": MODEL,
                        "prompt": "hi",
                        "stream": False,
                        "keep_alive": "24h",
                        "options": {"num_predict": 4},
                    }).encode("utf-8"),
                    headers={"Content-Type": "application/json"},
                )
                with urllib.request.urlopen(req, timeout=240) as r:
                    r.read()
                ps_out = run("ollama ps").stdout.strip()
                print(ps_out, flush=True)
                if "100% GPU" in ps_out:
                    print(f"LOADED_CTX={ctx}", flush=True)
                    loaded_ok = True
                    break
                if base_model in ps_out:
                    last_partial_ctx = ctx
                print(f"Context {ctx} did not fit 100% GPU; trying smaller...", flush=True)
            except Exception as exc:
                print(f"Warmup at ctx={ctx} failed ({exc}); trying smaller...", flush=True)
        if not loaded_ok:
            if last_partial_ctx is not None:
                print(f"LOADED_PARTIAL_GPU ctx={last_partial_ctx}", flush=True)
            else:
                raise RuntimeError("Failed to load model across all context candidates")

    # 7.5 Start or refresh SSE keepalive proxy on 0.0.0.0:11434 -> 127.0.0.1:11435
    def proxy_up() -> bool:
        try:
            with urllib.request.urlopen("http://127.0.0.1:11434/api/tags", timeout=3) as r:
                return r.status == 200
        except Exception:
            return False

    print("Starting SSE keepalive proxy on 0.0.0.0:11434 -> 127.0.0.1:11435...", flush=True)
    run("tmux kill-session -t sse-proxy 2>/dev/null || true", check=False)
    run(f"pkill -f '{PROXY_DST}' 2>/dev/null || true", check=False)
    time.sleep(1)
    run(f"tmux new-session -d -s sse-proxy '{run_sse_proxy}'")
    for _ in range(15):
        if proxy_up():
            break
        time.sleep(1)
    if not proxy_up():
        log_tail = run("tail -n 20 /var/log/sse-proxy.log 2>/dev/null || true", check=False).stdout
        raise RuntimeError(f"sse_proxy failed to stay alive: {log_tail}")

    # 8. Start cloudflared in tmux tunnel-named
    if run("pgrep -x cloudflared", check=False).returncode != 0:
        print("Starting cloudflared named tunnel...", flush=True)
        run("tmux kill-session -t tunnel-named 2>/dev/null || true", check=False)
        run(f"tmux new-session -d -s tunnel-named '{run_tunnel}'")
        time.sleep(5)
    if run("pgrep -x cloudflared", check=False).returncode != 0:
        log_tail = run("tail -n 20 /var/log/cloudflared.log 2>/dev/null || true", check=False).stdout
        raise RuntimeError(f"cloudflared failed to stay alive: {log_tail}")

    mem = run("nvidia-smi --query-gpu=memory.used,memory.total --format=csv,noheader").stdout.strip()
    print(f"BOOTSTRAP_OK vram={mem}", flush=True)
    return 0


if __name__ == "__main__":
    _rc = main()
    if _rc != 0:
        sys.exit(_rc)
