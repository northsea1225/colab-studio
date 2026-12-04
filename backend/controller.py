#!/usr/bin/env python3
"""On-demand Colab Qwen3.8-27B controller & kernel keep-alive runner."""

import fcntl
import json
import os
import re
import select
import signal
import subprocess
import sys
import time
import urllib.request

VENV_PY = "/opt/colab-qwen/.venv/bin/python"
COLAB = "/opt/colab-qwen/.venv/bin/colab"
ACCOUNTS_MGR = "/opt/colab-qwen/accounts_manager.py"
INDEX_PATH = "/etc/colab-qwen/accounts.json"
RUNNING_ACC_PATH = "/run/colab-qwen-active-account"
SESSION = "qwen-uncensored"
ADC_PATH = "/etc/colab-qwen/adc.json"
TOKEN_PATH = "/etc/colab-qwen/tunnel-token"
BOOTSTRAP_PATH = "/opt/colab-qwen/remote_bootstrap.py"
HEARTBEAT_PATH = "/opt/colab-qwen/remote_heartbeat.py"
SSE_PROXY_PATH = "/opt/colab-qwen/sse_proxy.py"
LOCK_PATH = "/run/colab-qwen.lock"
_RAW_PUBLIC = os.environ.get("PUBLIC_URL", "https://llm.example.com/api/tags").strip().rstrip("/")
PUBLIC_URL = _RAW_PUBLIC if _RAW_PUBLIC.endswith("/api/tags") else (_RAW_PUBLIC + "/api/tags")
GPU_TYPE = os.environ.get("GPU_TYPE", "A100").strip().upper() or "A100"
HIGH_MEM = os.environ.get("HIGH_MEM", "0").strip().lower() in ("1", "true", "yes", "on")
MODEL_NAME = os.environ.get("MODEL_NAME", "huihui_ai/Qwen3.8-abliterated:latest").strip() or "huihui_ai/Qwen3.8-abliterated:latest"
MIN_CU = float(os.environ.get("MIN_CU", "10.0"))
IDLE_STOP_MINUTES = os.environ.get("IDLE_STOP_MINUTES", "45")
OLLAMA_CONTEXT_LENGTH = os.environ.get("OLLAMA_CONTEXT_LENGTH", "262144")
OLLAMA_NUM_PARALLEL = os.environ.get("OLLAMA_NUM_PARALLEL", "1")
BACKOFF = [60, 120, 180, 300]

STOP_REQUESTED = False


def _on_signal(signum, _frame):
    global STOP_REQUESTED
    STOP_REQUESTED = True
    print(f"Signal {signum} received; exiting controller cleanly.", flush=True)


signal.signal(signal.SIGTERM, _on_signal)
signal.signal(signal.SIGINT, _on_signal)


def _kill_proc(p: subprocess.Popen) -> None:
    try:
        p.terminate()
        p.wait(timeout=5)
    except Exception:
        try:
            p.kill()
            p.wait(timeout=5)
        except Exception:
            pass


def get_effective_min_cu() -> float:
    try:
        with open(INDEX_PATH, "r", encoding="utf-8") as f:
            idx = json.load(f)
        active = idx.get("active")
        if active and active in idx.get("accounts", {}):
            per = idx["accounts"][active].get("min_cu")
            if per is not None:
                return float(per)
        if idx.get("min_cu") is not None:
            return float(idx["min_cu"])
    except Exception:
        pass
    return MIN_CU


def select_account_for_start() -> bool:
    if not os.path.exists(ACCOUNTS_MGR):
        return os.path.exists(ADC_PATH)
    try:
        p = subprocess.run(
            [VENV_PY, ACCOUNTS_MGR, "select-for-start", "--gpu", GPU_TYPE],
            text=True,
            capture_output=True,
            timeout=45,
        )
        raw = (p.stdout or "").strip()
        data = json.loads(raw) if raw else {}
        if p.returncode != 0 or not data.get("ok"):
            err = data.get("error") or (p.stderr or raw or "no eligible account")
            reasons = data.get("reasons") or {}
            print(f"ERROR: Account selection failed: {err} {json.dumps(reasons, ensure_ascii=False)}", flush=True)
            return False
        sel = data.get("selected")
        prev = data.get("switched_from")
        email = data.get("email")
        cu = data.get("cu_balance")
        tier = data.get("tier_hint")
        if prev:
            print(
                f"Auto-failover: switched Colab account from {prev} to {sel} "
                f"({email}, CU={cu}, tier={tier})",
                flush=True,
            )
        else:
            print(f"Selected Colab account: {sel} ({email}, CU={cu}, tier={tier})", flush=True)
        return True
    except Exception as exc:
        print(f"select-for-start error ({exc}); falling back to adc.json", flush=True)
        return os.path.exists(ADC_PATH)


def _clear_running_marker() -> None:
    try:
        os.remove(RUNNING_ACC_PATH)
    except FileNotFoundError:
        pass


def run_colab(
    args: list[str],
    timeout: int = 120,
    stream: bool = False,
    idle_timeout: int | None = None,
) -> tuple[int, str]:
    env = os.environ.copy()
    env["GOOGLE_APPLICATION_CREDENTIALS"] = ADC_PATH
    cmd = [COLAB, "--auth=adc"] + args
    if not stream:
        p = subprocess.run(cmd, env=env, text=True, capture_output=True, timeout=timeout)
        return p.returncode, (p.stdout or "") + (p.stderr or "")

    p = subprocess.Popen(cmd, env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    assert p.stdout is not None
    fd = p.stdout.fileno()
    os.set_blocking(fd, False)

    lines: list[str] = []
    buf = b""
    start = time.monotonic()
    last_out = start
    timed_out = False

    while not STOP_REQUESTED:
        now = time.monotonic()
        if now - start > timeout:
            print(f"colab command exceeded wall timeout ({timeout}s); killing.", flush=True)
            timed_out = True
            break
        if idle_timeout is not None and now - last_out > idle_timeout:
            print(f"colab command silent for {idle_timeout}s; killing hung process.", flush=True)
            timed_out = True
            break
        if "RuntimeError: Connection was lost." in "".join(lines[-5:]):
            time.sleep(2)
            if p.poll() is None:
                print("Detected hung colab process after connection loss; killing.", flush=True)
                _kill_proc(p)
                break

        ready, _, _ = select.select([fd], [], [], 2.0)
        if ready:
            try:
                chunk = os.read(fd, 8192)
            except BlockingIOError:
                chunk = b""
            if not chunk:
                break
            last_out = time.monotonic()
            buf += chunk
            while b"\n" in buf:
                raw_line, buf = buf.split(b"\n", 1)
                line = raw_line.decode("utf-8", "replace")
                lines.append(line + "\n")
                print(line, flush=True)
        elif p.poll() is not None:
            break

    if buf:
        line = buf.decode("utf-8", "replace")
        lines.append(line)
        print(line, flush=True)

    if STOP_REQUESTED or timed_out:
        _kill_proc(p)
    try:
        rc = p.wait(timeout=5)
    except subprocess.TimeoutExpired:
        _kill_proc(p)
        rc = 124
    if timed_out and rc == 0:
        rc = 124
    return rc, "".join(lines)


def session_exists() -> bool:
    rc, out = run_colab(["sessions"], timeout=30)
    if rc != 0:
        print(f"colab sessions warning (rc={rc}): {out.strip()}", flush=True)
        return False
    return SESSION in out


def check_cu_ok() -> bool:
    floor = get_effective_min_cu()
    rc, out = run_colab(["usage"], timeout=30)
    print(f"colab usage (rc={rc}): {out.strip()}", flush=True)
    if rc != 0:
        return True
    m = re.search(r"([0-9]+(?:\.[0-9]+)?)\s*(?:CU|CCU|compute\s*units?|balance)", out, re.I)
    if m:
        val = float(m.group(1))
        if val < floor:
            print(f"ERROR: Remaining CU ({val}) below safety floor {floor}; refusing to provision.", flush=True)
            return False
    return True


def probe_public() -> bool:
    try:
        req = urllib.request.Request(PUBLIC_URL, headers={"User-Agent": "curl/8.7.1"})
        with urllib.request.urlopen(req, timeout=20) as r:
            if r.status != 200:
                return False
            body = r.read().decode("utf-8", "replace")
            base_name = MODEL_NAME[:-7] if MODEL_NAME.endswith(":latest") else MODEL_NAME
            return (MODEL_NAME in body) or (base_name in body)
    except Exception:
        return False


def ensure_session_provisioned() -> bool:
    if session_exists():
        print(f"Existing session '{SESSION}' found.", flush=True)
        return True
    if not select_account_for_start():
        return False
    if session_exists():
        print(f"Existing session '{SESSION}' found on selected account.", flush=True)
        return True
    if not check_cu_ok():
        return False
    attempt = 0
    while not STOP_REQUESTED:
        hm_label = " --high-mem" if (HIGH_MEM and GPU_TYPE in ("T4", "A100", "H100")) else ""
        print(f"Provisioning new {GPU_TYPE}{hm_label} session '{SESSION}' for model '{MODEL_NAME}' (attempt {attempt + 1})...", flush=True)
        new_args = ["new", "-s", SESSION, "--gpu", GPU_TYPE]
        if HIGH_MEM and GPU_TYPE in ("T4", "A100", "H100"):
            new_args.append("--high-mem")
        rc, out = run_colab(new_args, timeout=180)
        print(out.strip(), flush=True)
        if rc == 0:
            return True
        if "already" in out.lower() and session_exists():
            return True
        delay = BACKOFF[min(attempt, len(BACKOFF) - 1)]
        attempt += 1
        print(f"Provision failed (rc={rc}); retrying in {delay}s...", flush=True)
        for _ in range(delay):
            if STOP_REQUESTED:
                return False
            time.sleep(1)
    return False


def bootstrap_and_verify() -> bool:
    rc, out = run_colab(["upload", "-s", SESSION, TOKEN_PATH, "/tmp/qwen-token.txt"], timeout=60)
    if rc != 0:
        print(f"upload token failed (rc={rc}): {out.strip()}", flush=True)
        return False

    rc, out = run_colab(["upload", "-s", SESSION, SSE_PROXY_PATH, "/tmp/sse_proxy.py"], timeout=60)
    if rc != 0:
        print(f"upload sse_proxy failed (rc={rc}): {out.strip()}", flush=True)
        return False

    print("Running remote_bootstrap.py...", flush=True)
    rc, out = run_colab(
        [
            "exec",
            "-s",
            SESSION,
            "--timeout",
            "900",
            "--env",
            f"GPU_TYPE={GPU_TYPE}",
            "--env",
            f"MODEL_NAME={MODEL_NAME}",
            "--env",
            f"OLLAMA_CONTEXT_LENGTH={OLLAMA_CONTEXT_LENGTH}",
            "--env",
            f"OLLAMA_NUM_PARALLEL={OLLAMA_NUM_PARALLEL}",
            "-f",
            BOOTSTRAP_PATH,
        ],
        timeout=1200,
        stream=True,
    )
    if "WRONG_GPU" in out or rc == 42:
        print(f"WRONG_GPU detected (expected {GPU_TYPE})! Stopping session immediately to protect quota.", flush=True)
        run_colab(["stop", "-s", SESSION], timeout=60)
        sys.exit(42)
    if rc != 0 or "BOOTSTRAP_OK" not in out:
        print(f"Bootstrap failed (rc={rc})", flush=True)
        return False

    for i in range(10):
        if STOP_REQUESTED:
            return False
        if probe_public():
            print(f"Verified public endpoint {PUBLIC_URL} serves {MODEL_NAME}.", flush=True)
            return True
        print(f"Waiting for public tunnel propagation ({i + 1}/10)...", flush=True)
        time.sleep(3)
    print("WARNING: tunnel not yet 200 at public URL after 30s; continuing into heartbeat.", flush=True)
    return True


def main() -> int:
    lock_fd = os.open(LOCK_PATH, os.O_CREAT | os.O_RDWR, 0o600)
    try:
        fcntl.flock(lock_fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        print("Another controller instance holds /run/colab-qwen.lock; exiting.", file=sys.stderr)
        return 1

    if not os.path.exists(TOKEN_PATH):
        print("Missing /etc/colab-qwen/tunnel-token.", file=sys.stderr)
        return 2

    if not select_account_for_start():
        return 3

    if not os.path.exists(ADC_PATH):
        print("Missing /etc/colab-qwen/adc.json after account selection.", file=sys.stderr)
        return 2

    print(
        f"Controller started (GPU={GPU_TYPE}, HIGH_MEM={HIGH_MEM}, MODEL={MODEL_NAME}, "
        f"IDLE_STOP_MINUTES={IDLE_STOP_MINUTES}, OLLAMA_CONTEXT_LENGTH={OLLAMA_CONTEXT_LENGTH}, OLLAMA_NUM_PARALLEL={OLLAMA_NUM_PARALLEL}).",
        flush=True,
    )

    try:
        while not STOP_REQUESTED:
            if not ensure_session_provisioned():
                return 3 if not STOP_REQUESTED else 0
            if not bootstrap_and_verify():
                if STOP_REQUESTED:
                    break
                time.sleep(15)
                continue

            # Active kernel heartbeat loop
            while not STOP_REQUESTED:
                rc, out = run_colab(
                    [
                        "exec",
                        "-s",
                        SESSION,
                        "--timeout",
                        "120",
                        "--env",
                        f"IDLE_STOP_MINUTES={IDLE_STOP_MINUTES}",
                        "-f",
                        HEARTBEAT_PATH,
                    ],
                    timeout=720,
                    stream=True,
                    idle_timeout=150,
                )
                if STOP_REQUESTED:
                    break
                if "IDLE_TIMEOUT_REACHED" in out:
                    print(f"Idle timeout reached ({IDLE_STOP_MINUTES}m). Stopping Colab session '{SESSION}' to save CU...", flush=True)
                    stop_rc, stop_out = run_colab(["stop", "-s", SESSION], timeout=60)
                    print(f"colab stop (rc={stop_rc}): {stop_out.strip()}", flush=True)
                    u_rc, u_out = run_colab(["usage"], timeout=30)
                    print(f"colab usage (rc={u_rc}): {u_out.strip()}", flush=True)
                    _clear_running_marker()
                    return 0
                if rc == 0:
                    continue
                print(f"Heartbeat exec ended with rc={rc}; verifying session status...", flush=True)
                if not session_exists():
                    print("Session disappeared from Colab backend; will re-provision.", flush=True)
                    break
                print("Session still alive; re-running bootstrap/heartbeat in 15s...", flush=True)
                time.sleep(15)
                break
    finally:
        if STOP_REQUESTED:
            _clear_running_marker()

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
