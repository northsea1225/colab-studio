# Colab Studio (`v3.2.0`)

A native **macOS SwiftUI + Menu Bar control center** and lightweight **Linux VPS controller** for provisioning on-demand **Google Colab multi-GPU instances (`H100` / `A100` / `G4` / `L4` / `T4`)** running **Pure Ollama**, complete with **SSE keepalive proxy** (preventing Cloudflare 524 timeouts), **live model hot-swapping**, **online Ollama & HuggingFace GGUF market search**, and **GPU-aware multi-account pooling**.

---

## Key Features

* **Multi-GPU On-Demand Provisioning**: Select `H100 (80GB)`, `A100 (40GB)`, `G4 (96GB)`, `L4 (24GB)`, or `T4 (16GB)` plus optional `--high-mem`, configurable context length (`32K–256K+`), parallelism, and idle auto-shutdown to save Colab Compute Units (CU).
* **62 Built-In Curated Models + Live Online Explorer**:
  * Curated local Ollama catalog (`backend/config_manager.py`) across 8 categories (2026 Flagships, Uncensored/Abliterated, Coding Agents, Reasoning, Vision/OCR, Lightweight, H100/G4 Flagships, Embeddings).
  * In-app live search for **Ollama Library/Community** (`ollama.com`) and **HuggingFace GGUF** (`huggingface.co/api/models`), inspecting exact quantization tags (`Q4_K_M`, `UD-Q4_K_XL`, etc.) and VRAM requirements before deploying.
* **Zero-Restart Live Model Hot-Swap**: Pull, load, unload, and delete models directly on the running Colab GPU with real-time progress bar (`%`, speed MB/s), cancellation support, and VRAM offload verification.
* **SSE Keepalive Anti-Disconnect Proxy**: `backend/sse_proxy.py` fronts Ollama on Colab (`:11434 -> 127.0.0.1:11435`), immediately flushing HTTP `200 text/event-stream` and emitting `: keepalive` heartbeats every 15s for streaming `/v1/chat/completions`, `/v1/completions`, and `/v1/responses`.
* **Multi-Account Pool & Auto-Failover**: Manage multiple Google Colab accounts with live CU balance queries, per-GPU entitlement detection (`eligible_gpus`), priority reordering, minimum-CU thresholds, and automatic failover on quota/permissions errors.
* **Native macOS SwiftUI + Menu Bar App (`macos/`)**:
  * Real-time telemetry (CU balance, burn rate, VRAM usage, idle countdown, public HTTPS latency, 5-stage boot progress).
  * Streaming TTFT & `tok/s` chat benchmark diagnostics, keyword-filtered live logs, one-click GPU-switch restart, and optional `magpie` gateway sync.

---

## Architecture

```text
+-----------------------------------+        SSH / HTTPS         +------------------------------------+
|   macOS Colab Studio.app (SwiftUI)| -------------------------> |     VPS Controller (systemd)       |
|   Menu Bar + CLI (scripts/*.sh)   |                            |  controller.py / config_manager.py |
+-----------------------------------+                            |  accounts_manager.py               |
                 |                                               +------------------------------------+
                 | OpenAI / Ollama HTTPS API                                        |
                 v                                                       google-colab-cli (OAuth)
+-----------------------------------+       Cloudflare Named Tunnel                 v
|  Public Endpoint ($BASE_URL)      | <------------------------- +------------------------------------+
+-----------------------------------+                            |  Google Colab GPU Runtime          |
                                                                 |  cloudflared -> sse_proxy (:11434) |
                                                                 |              -> ollama (:11435)    |
                                                                 +------------------------------------+
```

---

## Quick Start

### 1. VPS Controller Setup (`/opt/colab-qwen` & `/etc/colab-qwen`)

1. Copy `backend/*.py` to `/opt/colab-qwen/` (`chmod 700`) and create a Python virtual environment:
   ```bash
   sudo mkdir -p /opt/colab-qwen /etc/colab-qwen
   sudo chmod 700 /opt/colab-qwen /etc/colab-qwen
   sudo python3 -m venv /opt/colab-qwen/.venv
   sudo /opt/colab-qwen/.venv/bin/pip install -r backend/requirements.txt
   ```
2. Create `/etc/colab-qwen/config.env` (`chmod 600`) from `backend/config.env.example` and put your Cloudflare Named Tunnel token into `/etc/colab-qwen/tunnel-token` (`chmod 600`).
3. Authorize at least one Google Colab account (requires OAuth client JSON at `/etc/colab-qwen/client_secret.json` or running `accounts_manager.py auth-start`):
   ```bash
   sudo /opt/colab-qwen/.venv/bin/python /opt/colab-qwen/accounts_manager.py auth-start --label main
   ```
4. Install `backend/colab-qwen.service` to `/etc/systemd/system/colab-qwen.service` and keep it disabled at boot (on-demand only):
   ```bash
   sudo systemctl daemon-reload
   sudo systemctl disable colab-qwen.service
   ```

### 2. Local Configuration & macOS App Build

1. Copy `.env.example` to `.env` and fill in your endpoint URL and VPS SSH connection details:
   ```bash
   cp .env.example .env
   ```
2. Build & launch `~/Applications/Colab Studio.app` (requires macOS 14+ and Xcode Command Line Tools):
   ```bash
   ./macos/build-app.sh
   open ~/Applications/"Colab Studio.app"
   ```

### 3. CLI Usage

```bash
./scripts/colab-up.sh                 # Start Colab GPU instance and wait for readiness
./scripts/colab-status.sh             # Inspect public API, GPU pool, CU & logs
./scripts/colab-down.sh               # Stop GPU instance and release Colab session
./scripts/colab-accounts.sh list      # Inspect Google account CU balances & GPU permissions
./scripts/colab-app-helper.sh test-chat
```

---

## Security Notes

* Never commit `.env`, `secrets/`, SSH keys, OAuth credentials (`adc.json`, `accounts.json`), or Cloudflare tunnel tokens.
* All runtime secrets on the VPS live outside the repo under `/etc/colab-qwen/` (`chmod 700`, files `600`).

## License

MIT License — see [LICENSE](LICENSE).
