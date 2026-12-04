#!/usr/bin/env python3
"""Manage Colab Studio runtime config (/etc/colab-qwen/config.env) & model catalog."""

import argparse
import fcntl
import json
import os
import re
import subprocess

CONFIG_PATH = "/etc/colab-qwen/config.env"
CATALOG_PATH = "/etc/colab-qwen/models_catalog.json"
LOCK_PATH = "/run/colab-qwen-config.lock"

VALID_GPUS = ("H100", "A100", "G4", "L4", "T4")
MODEL_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._/:@-]{1,159}$")

GPU_PROFILES = [
    {
        "id": "H100",
        "name": "H100 80GB",
        "vram_gb": 80,
        "tier": "Ultra",
        "cu_hint": "~11-13 CU/h",
        "supports_high_mem": True,
        "desc": "80GB HBM3 · 70B 旗舰与超大上下文",
    },
    {
        "id": "A100",
        "name": "A100 40GB",
        "vram_gb": 40,
        "tier": "Pro/Ultra",
        "cu_hint": "~7-8 CU/h",
        "supports_high_mem": True,
        "desc": "40GB HBM2e · 27B-32B 256K 主力",
    },
    {
        "id": "G4",
        "name": "G4 GPU",
        "vram_gb": 96,
        "tier": "Pro/Ultra",
        "cu_hint": "按配额计费",
        "supports_high_mem": False,
        "desc": "新一代工作站卡 · 大显存高性价比",
    },
    {
        "id": "L4",
        "name": "L4 24GB",
        "vram_gb": 24,
        "tier": "Pro/Ultra",
        "cu_hint": "~4.8 CU/h",
        "supports_high_mem": False,
        "desc": "24GB · 14B-30B MoE 均衡之选",
    },
    {
        "id": "T4",
        "name": "T4 16GB",
        "vram_gb": 16,
        "tier": "Free/Pro/Ultra",
        "cu_hint": "~1.2-2 CU/h",
        "supports_high_mem": True,
        "desc": "16GB · 8B-14B 超省 CU 轻量卡",
    },
]


def _m(mid: str, label: str, cat: str, size_gb: float, min_gpu: str, ctx: int, notes: str) -> dict:
    return {
        "id": mid,
        "label": label,
        "category": cat,
        "size_gb": size_gb,
        "min_gpu": min_gpu,
        "recommended_ctx": ctx,
        "builtin": True,
        "notes": notes,
    }


DEFAULT_CATALOG = [
    # --- 无审查 (10) ---
    _m("huihui_ai/Qwen3.8-abliterated:latest", "Qwen3.8 27B Abliterated", "无审查", 18.0, "A100", 262144, "主力无审查编程/视觉/推理模型，A100 全显存跑满 256K"),
    _m("huihui_ai/Qwen3.8-abliterated:27b-q5_K", "Qwen3.8 27B Abliterated Q5", "无审查", 20.0, "A100", 262144, "Qwen3.8 27B 无审查 Q5_K 更高精度量化版"),
    _m("huihui_ai/Qwen3.8-abliterated:27b-q3_K", "Qwen3.8 27B Abliterated Q3", "无审查", 14.0, "L4", 262144, "Qwen3.8 27B 无审查轻量量化，L4 24GB 即可流畅运行"),
    _m("huihui_ai/gemma-4-abliterated:31b", "Gemma 4 31B Abliterated", "无审查", 20.0, "A100", 262144, "Gemma 4 31B 无审查全模态（图文音+工具+思考）"),
    _m("huihui_ai/gemma-4-abliterated:26b", "Gemma 4 26B MoE Abliterated", "无审查", 18.0, "L4", 262144, "Gemma 4 26B MoE 无审查版，生成极快且适配 L4"),
    _m("huihui_ai/Qwen3.6-abliterated:35b", "Qwen3.6 35B MoE Abliterated", "无审查", 24.0, "A100", 262144, "Qwen3.6 35B MoE 无审查 Agent 编码与长思考模型"),
    _m("huihui_ai/qwen3.5-abliterated:9b", "Qwen3.5 9B Abliterated", "无审查", 6.6, "T4", 262144, "Qwen3.5 9B 无审查轻量多模态，T4 省 CU 极速响应"),
    _m("huihui_ai/glm-4.7-flash-abliterated:latest", "GLM-4.7-Flash Abliterated", "无审查", 19.0, "L4", 131072, "智谱 30B 级 MoE 无审查版，中文创作与工具调用强"),
    _m("huihui_ai/qwen3-coder-next-abliterated:latest", "Qwen3-Coder-Next 80B Abliterated", "无审查", 52.0, "H100", 262144, "80B MoE 无审查代码旗舰，适配 H100 / G4"),
    _m("huihui_ai/qwen3-next-abliterated:80b", "Qwen3-Next 80B Abliterated", "无审查", 48.0, "H100", 262144, "80B MoE 无审查推理旗舰，适配 H100 / G4"),

    # --- 2026 前沿主力 (9) ---
    _m("qwen3.8:latest", "Qwen3.8 27B", "2026 前沿主力", 18.0, "A100", 262144, "阿里 Qwen3.8 27B 官方版（视觉+工具+思考，256K）"),
    _m("qwen3.8:27b-mtp-q8_0", "Qwen3.8 27B Q8_0", "2026 前沿主力", 30.0, "A100", 131072, "Qwen3.8 27B Q8_0 近无损高精度版本"),
    _m("qwen3.6:35b", "Qwen3.6 35B MoE", "2026 前沿主力", 23.0, "A100", 262144, "Qwen3.6 35B MoE 官方版，长程 Agent 与深度思考"),
    _m("qwen3.6:27b-coding", "Qwen3.6 27B Coding", "2026 前沿主力", 18.0, "L4", 262144, "Qwen3.6 27B 编码特化版，L4 / A100 均适配"),
    _m("gemma4:31b", "Gemma 4 31B", "2026 前沿主力", 19.0, "A100", 262144, "Google Gemma 4 31B 稠密旗舰（图文音+工具+思考）"),
    _m("gemma4:26b", "Gemma 4 26B MoE", "2026 前沿主力", 16.0, "L4", 262144, "Google Gemma 4 26B MoE，L4 24GB 即可高速运行"),
    _m("inkling-2-mini:latest", "Inkling-2 Mini 26B MoE", "2026 前沿主力", 19.0, "L4", 262144, "Thinking Machines 26B MoE（5.4B 激活，原生支持 1M）"),
    _m("nemotron-3.5-lightning:30b", "Nemotron 3.5 Lightning 30B", "2026 前沿主力", 19.0, "L4", 262144, "NVIDIA 30B MoE 极速推理模型（原生 1M 上下文）"),
    _m("glm-4.7-flash:latest", "GLM-4.7-Flash 30B", "2026 前沿主力", 19.0, "L4", 131072, "智谱 30B 级 MoE 中文/代码高效模型"),

    # --- 代码 Agent (9) ---
    _m("flint-1.1:latest", "Flint 1.1 40B MoE", "代码 Agent", 24.0, "A100", 262144, "Recursive 40B MoE（2B 激活）专攻代码 Agent"),
    _m("qwen3-coder:30b", "Qwen3-Coder 30B MoE", "代码 Agent", 19.0, "L4", 131072, "MoE 架构代码专用，生成极快，L4 / A100 均适配"),
    _m("devstral-small-2:24b", "Devstral Small 2 24B", "代码 Agent", 15.0, "L4", 262144, "Mistral 24B 代码库 Agent（原生 384K 上下文）"),
    _m("devstral:24b", "Devstral 24B", "代码 Agent", 14.0, "L4", 131072, "Mistral 经典 24B SWE-bench 代码 Agent 模型"),
    _m("qwen2.5-coder:32b", "Qwen2.5-Coder 32B", "代码 Agent", 20.0, "A100", 32768, "经典稳定的代码补全与工程重构模型"),
    _m("qwen2.5-coder:14b", "Qwen2.5-Coder 14B", "代码 Agent", 9.0, "T4", 32768, "T4 16GB 省 CU 写代码高性价比主力"),
    _m("mimo-v2.6:9b", "MiMo-V2.6 9B", "代码 Agent", 6.6, "T4", 262144, "小米 MiMo 9B 视觉+代码 Agent 轻量黑马"),
    _m("ripple-preview:65b", "Ripple Preview 65B", "代码 Agent", 39.0, "H100", 262144, "65B 稠密编程 Agent 模型（原生超长上下文，H100/G4）"),
    _m("qwen3-coder-next:latest", "Qwen3-Coder-Next 80B", "代码 Agent", 52.0, "H100", 262144, "阿里 80B MoE 旗舰代码模型（H100 / G4）"),

    # --- 深度推理 (8) ---
    _m("qwen3:32b", "Qwen3 32B", "深度推理", 20.0, "A100", 32768, "通义千问 3 旗舰稠密推理模型，支持思考/非思考双模式"),
    _m("qwen3:30b", "Qwen3 30B-A3B MoE", "深度推理", 19.0, "L4", 131072, "Qwen3 30B MoE，256K 上下文高吞吐推理"),
    _m("deepseek-r1:32b", "DeepSeek-R1 32B", "深度推理", 20.0, "A100", 131072, "深度推理与数学/代码分析强模型"),
    _m("deepseek-r1:14b", "DeepSeek-R1 14B", "深度推理", 9.0, "T4", 131072, "T4 16GB 即可全显存运行的深度思考模型"),
    _m("gpt-oss:20b", "GPT-OSS 20B", "深度推理", 14.0, "L4", 131072, "OpenAI 开源 20B 推理模型，L4 24GB 流畅运行"),
    _m("magistral:24b", "Magistral 24B", "深度推理", 14.0, "L4", 32768, "Mistral 24B 多语言慢思考推理模型"),
    _m("phi4-reasoning:14b", "Phi-4 Reasoning 14B", "深度推理", 11.0, "T4", 32768, "Microsoft Phi-4 14B 数学与逻辑推理特化版"),
    _m("cogito:32b", "Cogito 32B", "深度推理", 20.0, "A100", 131072, "Deep Cogito 32B 混合深度推理模型"),

    # --- 视觉与多模态 (6) ---
    _m("qwen3-vl:32b", "Qwen3-VL 32B", "视觉与多模态", 21.0, "A100", 262144, "Qwen3-VL 32B 视觉理解与 GUI 识图主力"),
    _m("qwen3-vl:8b", "Qwen3-VL 8B", "视觉与多模态", 6.2, "T4", 262144, "Qwen3-VL 8B 轻量多模态识图（T4 即可流畅运行）"),
    _m("gemma3:27b", "Gemma 3 27B", "视觉与多模态", 17.0, "L4", 131072, "Google 27B 多模态通用模型，支持图文理解"),
    _m("molmo3:8b", "Molmo 3 8B", "视觉与多模态", 7.4, "T4", 16384, "Ai2 开源视觉定位与多图/3D 空间理解模型"),
    _m("glm-ocr:latest", "GLM-OCR", "视觉与多模态", 2.7, "T4", 131072, "智谱复杂文档版面解析与 OCR 专用（仅 2.7GB）"),
    _m("deepseek-ocr:latest", "DeepSeek-OCR 3B", "视觉与多模态", 6.7, "T4", 8192, "DeepSeek 高效文档 OCR 识别模型"),

    # --- 轻量省 CU (8) ---
    _m("gemma4:12b", "Gemma 4 12B", "轻量省 CU", 7.7, "T4", 262144, "Google Gemma 4 12B 全模态，T4 16GB 性价比之王"),
    _m("gemma4:e4b", "Gemma 4 E4B", "轻量省 CU", 6.6, "T4", 131072, "Google Gemma 4 E4B 极速多模态轻量主力"),
    _m("qwen3.5:9b", "Qwen3.5 9B", "轻量省 CU", 6.6, "T4", 262144, "Qwen3.5 9B（视觉+工具+思考+256K），超省 CU"),
    _m("qwen3:14b", "Qwen3 14B", "轻量省 CU", 9.3, "T4", 32768, "T4 16GB 全显存运行，日常极省 CU"),
    _m("qwen3:8b", "Qwen3 8B", "轻量省 CU", 5.2, "T4", 32768, "超高速轻量模型，适合高并发与 T4 档位"),
    _m("mistral-small3.2:24b", "Mistral Small 3.2 24B", "轻量省 CU", 15.0, "L4", 131072, "Mistral 24B 欧洲多语言+视觉与工具调用"),
    _m("phi4:14b", "Phi-4 14B", "轻量省 CU", 9.1, "T4", 16384, "Microsoft Phi-4 14B 高质量英文与 STEM 模型"),
    _m("translategemma:12b", "TranslateGemma 12B", "轻量省 CU", 8.1, "T4", 131072, "Google TranslateGemma 12B 专业多语种翻译"),

    # --- H100 / G4 旗舰 (9) ---
    _m("gpt-oss:120b", "GPT-OSS 120B MoE", "H100 / G4 旗舰", 65.0, "H100", 131072, "OpenAI 开源 120B MoE 顶级推理旗舰（H100 / G4）"),
    _m("qwen3-next:80b", "Qwen3-Next 80B MoE", "H100 / G4 旗舰", 50.0, "H100", 262144, "Qwen3-Next 80B-A3B MoE，H100 跑满 256K"),
    _m("qwen3.5:122b", "Qwen3.5 122B", "H100 / G4 旗舰", 81.0, "G4", 262144, "Qwen3.5 122B 超大视觉/推理旗舰（需 G4 96GB）"),
    _m("devstral-2:123b", "Devstral 2 123B", "H100 / G4 旗舰", 75.0, "H100", 262144, "Mistral 123B 顶级代码库重构 Agent（H100 / G4）"),
    _m("huihui_ai/devstral-2-abliterated:123b", "Devstral 2 123B Abliterated", "H100 / G4 旗舰", 75.0, "H100", 262144, "Devstral 2 123B 无审查版（H100 / G4）"),
    _m("llama4:scout", "Llama 4 Scout 109B MoE", "H100 / G4 旗舰", 67.0, "H100", 262144, "Meta Llama 4 Scout 16x17B MoE（超长上下文）"),
    _m("llama3.3:70b", "Llama 3.3 70B", "H100 / G4 旗舰", 43.0, "H100", 131072, "70B 通用英文与指令遵循旗舰（H100 / G4）"),
    _m("deepseek-r1:70b", "DeepSeek-R1 70B", "H100 / G4 旗舰", 43.0, "H100", 131072, "70B 深度推理旗舰（H100 / G4）"),
    _m("qwen2.5:72b", "Qwen2.5 72B", "H100 / G4 旗舰", 47.0, "H100", 32768, "中文/多语言 72B 经典旗舰（H100 / G4）"),

    # --- 向量嵌入 (3) ---
    _m("qwen3-embedding:8b", "Qwen3 Embedding 8B", "向量嵌入", 4.7, "T4", 32768, "Qwen3 8B 多语言长文本向量检索旗舰"),
    _m("bge-m3:latest", "BGE-M3", "向量嵌入", 1.2, "T4", 8192, "智源 BGE-M3 中英多语言 RAG 向量经典"),
    _m("embeddinggemma-2:latest", "EmbeddingGemma 2", "向量嵌入", 1.3, "T4", 262144, "Google 多模态向量嵌入模型（支持图文音）"),
]


def _with_lock() -> int:
    fd = os.open(LOCK_PATH, os.O_CREAT | os.O_RDWR, 0o600)
    fcntl.flock(fd, fcntl.LOCK_EX)
    return fd


def _release_lock(fd: int) -> None:
    try:
        fcntl.flock(fd, fcntl.LOCK_UN)
    finally:
        os.close(fd)


def _read_config() -> dict:
    raw = {}
    if os.path.exists(CONFIG_PATH):
        with open(CONFIG_PATH, "r", encoding="utf-8") as f:
            for line in f:
                s = line.strip()
                if not s or s.startswith("#") or "=" not in s:
                    continue
                k, v = s.split("=", 1)
                raw[k.strip()] = v.strip()

    gpu = (raw.get("GPU_TYPE") or "A100").upper()
    if gpu not in VALID_GPUS:
        gpu = "A100"
    high_mem = (raw.get("HIGH_MEM") or "0").lower() in ("1", "true", "yes", "on")
    model = (raw.get("MODEL_NAME") or "huihui_ai/Qwen3.8-abliterated:latest").strip()
    try:
        ctx = int(raw.get("OLLAMA_CONTEXT_LENGTH") or "262144")
    except ValueError:
        ctx = 262144
    try:
        par = int(raw.get("OLLAMA_NUM_PARALLEL") or "1")
    except ValueError:
        par = 1
    try:
        idle = int(raw.get("IDLE_STOP_MINUTES") or "45")
    except ValueError:
        idle = 45

    return {
        "gpu_type": gpu,
        "high_mem": high_mem,
        "model_name": model,
        "context_length": ctx,
        "num_parallel": par,
        "idle_stop_minutes": idle,
    }


def _write_config(cfg: dict) -> None:
    lines = [
        f"IDLE_STOP_MINUTES={int(cfg['idle_stop_minutes'])}",
        f"OLLAMA_CONTEXT_LENGTH={int(cfg['context_length'])}",
        f"OLLAMA_NUM_PARALLEL={int(cfg['num_parallel'])}",
        f"GPU_TYPE={cfg['gpu_type']}",
        f"HIGH_MEM={'1' if cfg['high_mem'] else '0'}",
        f"MODEL_NAME={cfg['model_name']}",
    ]
    tmp = CONFIG_PATH + ".tmp"
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        f.write("\n".join(lines) + "\n")
    os.chmod(tmp, 0o600)
    os.replace(tmp, CONFIG_PATH)


def _save_catalog(items: list[dict]) -> None:
    tmp = CATALOG_PATH + ".tmp"
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        json.dump(items, f, ensure_ascii=False, indent=2)
        f.write("\n")
    os.chmod(tmp, 0o600)
    os.replace(tmp, CATALOG_PATH)


def _load_catalog() -> list[dict]:
    builtin_ids = {m["id"] for m in DEFAULT_CATALOG}
    existing = []
    if os.path.exists(CATALOG_PATH):
        try:
            with open(CATALOG_PATH, "r", encoding="utf-8") as f:
                data = json.load(f)
            if isinstance(data, list):
                existing = data
        except Exception:
            existing = []

    custom = [
        x for x in existing
        if isinstance(x, dict) and not x.get("builtin", False) and x.get("id") not in builtin_ids
    ]
    merged = [dict(x) for x in DEFAULT_CATALOG] + custom
    if existing != merged:
        _save_catalog(merged)
    return merged


def _service_active() -> bool:
    p = subprocess.run(["systemctl", "is-active", "colab-qwen.service"], text=True, capture_output=True)
    return p.stdout.strip() in ("active", "activating")


def cmd_get(_args) -> int:
    lock_fd = _with_lock()
    try:
        cfg = _read_config()
        cat = _load_catalog()
        print(json.dumps({
            "ok": True,
            "config": cfg,
            "gpu_profiles": GPU_PROFILES,
            "catalog": cat,
        }, ensure_ascii=False))
        return 0
    finally:
        _release_lock(lock_fd)


def cmd_set(args) -> int:
    lock_fd = _with_lock()
    try:
        cfg = _read_config()
        restart_required = False
        is_running = _service_active()

        if args.gpu is not None:
            g = args.gpu.strip().upper()
            if g not in VALID_GPUS:
                print(json.dumps({"ok": False, "error": f"不支持的显卡类型：{g}"}, ensure_ascii=False))
                return 2
            if g != cfg["gpu_type"] and is_running:
                restart_required = True
            cfg["gpu_type"] = g

        if args.high_mem is not None:
            hm = args.high_mem.strip().lower() in ("1", "true", "yes", "on")
            if hm != cfg["high_mem"] and is_running:
                restart_required = True
            cfg["high_mem"] = hm

        if args.model is not None:
            m = args.model.strip()
            if not MODEL_RE.match(m):
                print(json.dumps({"ok": False, "error": f"非法模型 ID 格式：{m}"}, ensure_ascii=False))
                return 2
            cfg["model_name"] = m

        if args.ctx is not None:
            if not (4096 <= args.ctx <= 1048576):
                print(json.dumps({"ok": False, "error": "上下文长度须在 4096 到 1048576 之间"}, ensure_ascii=False))
                return 2
            if args.ctx != cfg["context_length"] and is_running:
                restart_required = True
            cfg["context_length"] = int(args.ctx)

        if args.parallel is not None:
            if not (1 <= args.parallel <= 8):
                print(json.dumps({"ok": False, "error": "并发数须在 1 到 8 之间"}, ensure_ascii=False))
                return 2
            if args.parallel != cfg["num_parallel"] and is_running:
                restart_required = True
            cfg["num_parallel"] = int(args.parallel)

        if args.idle is not None:
            if not (0 <= args.idle <= 720):
                print(json.dumps({"ok": False, "error": "闲置停机时间须在 0 到 720 分钟之间"}, ensure_ascii=False))
                return 2
            if args.idle != cfg["idle_stop_minutes"] and is_running:
                restart_required = True
            cfg["idle_stop_minutes"] = int(args.idle)

        _write_config(cfg)
        print(json.dumps({
            "ok": True,
            "config": cfg,
            "restart_required": restart_required,
        }, ensure_ascii=False))
        return 0
    finally:
        _release_lock(lock_fd)


def cmd_catalog_add(args) -> int:
    lock_fd = _with_lock()
    try:
        mid = args.model.strip()
        if not MODEL_RE.match(mid):
            print(json.dumps({"ok": False, "error": f"非法模型 ID：{mid}"}, ensure_ascii=False))
            return 2
        min_gpu = (args.min_gpu or "A100").strip().upper()
        if min_gpu not in VALID_GPUS:
            print(json.dumps({"ok": False, "error": f"非法最低显卡类型：{min_gpu}"}, ensure_ascii=False))
            return 2
        ctx = int(args.ctx or 65536)
        if not (4096 <= ctx <= 1048576):
            print(json.dumps({"ok": False, "error": "推荐上下文须在 4096 到 1048576 之间"}, ensure_ascii=False))
            return 2
        size_gb = round(max(0.5, float(args.size_gb or 10.0)), 1)
        label = (args.label or "").strip() or mid.split("/")[-1]
        cat_name = (args.category or "自定义").strip() or "自定义"
        notes = (args.notes or "").strip()

        cat = _load_catalog()
        for existing in cat:
            if existing.get("id") == mid and existing.get("builtin"):
                print(json.dumps({"ok": False, "error": f"模型 {mid} 已在内置列表中"}, ensure_ascii=False))
                return 3

        cat = [x for x in cat if x.get("id") != mid]
        entry = {
            "id": mid,
            "label": label,
            "category": cat_name,
            "size_gb": size_gb,
            "min_gpu": min_gpu,
            "recommended_ctx": ctx,
            "builtin": False,
            "notes": notes or "用户自定义模型",
        }
        cat.append(entry)
        _save_catalog(cat)
        print(json.dumps({"ok": True, "entry": entry, "catalog": cat}, ensure_ascii=False))
        return 0
    finally:
        _release_lock(lock_fd)


def cmd_catalog_remove(args) -> int:
    lock_fd = _with_lock()
    try:
        mid = args.id.strip()
        cat = _load_catalog()
        target = next((x for x in cat if x.get("id") == mid), None)
        if target is None:
            print(json.dumps({"ok": False, "error": f"模型不存在：{mid}"}, ensure_ascii=False))
            return 2
        if target.get("builtin"):
            print(json.dumps({"ok": False, "error": "内置预设模型不可删除"}, ensure_ascii=False))
            return 3
        cat = [x for x in cat if x.get("id") != mid]
        _save_catalog(cat)
        print(json.dumps({"ok": True, "removed": mid, "catalog": cat}, ensure_ascii=False))
        return 0
    finally:
        _release_lock(lock_fd)


def main() -> int:
    p = argparse.ArgumentParser(description="Manage Colab Studio runtime config & model catalog")
    sub = p.add_subparsers(dest="cmd", required=True)

    sub.add_parser("get")

    p_set = sub.add_parser("set")
    p_set.add_argument("--gpu", default=None)
    p_set.add_argument("--high-mem", default=None)
    p_set.add_argument("--model", default=None)
    p_set.add_argument("--ctx", type=int, default=None)
    p_set.add_argument("--parallel", type=int, default=None)
    p_set.add_argument("--idle", type=int, default=None)

    p_add = sub.add_parser("catalog-add")
    p_add.add_argument("--model", required=True)
    p_add.add_argument("--label", default="")
    p_add.add_argument("--category", default="自定义")
    p_add.add_argument("--size-gb", type=float, default=10.0)
    p_add.add_argument("--min-gpu", default="A100")
    p_add.add_argument("--ctx", type=int, default=65536)
    p_add.add_argument("--notes", default="")

    p_rm = sub.add_parser("catalog-remove")
    p_rm.add_argument("id")

    args = p.parse_args()
    return {
        "get": cmd_get,
        "set": cmd_set,
        "catalog-add": cmd_catalog_add,
        "catalog-remove": cmd_catalog_remove,
    }[args.cmd](args)


if __name__ == "__main__":
    raise SystemExit(main())
