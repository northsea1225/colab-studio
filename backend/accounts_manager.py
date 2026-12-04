#!/usr/bin/env python3
"""Multi-account pool manager for Colab Studio."""

import argparse
from concurrent.futures import ThreadPoolExecutor
import datetime
import fcntl
from importlib import resources
import json
import os
import re
import subprocess
import sys
import urllib.parse

from colab_cli.client import ACCEPT_JSON_HEADER, COLAB_CLIENT_AGENT_HEADER, Prod
from google.auth.transport.requests import AuthorizedSession, Request
from google.oauth2.credentials import Credentials
from google_auth_oauthlib.flow import InstalledAppFlow

SCOPES = [
    "openid",
    "https://www.googleapis.com/auth/cloud-platform",
    "https://www.googleapis.com/auth/userinfo.email",
    "https://www.googleapis.com/auth/colaboratory",
]
REMOTE_REDIRECT_URI = "https://sdk.cloud.google.com/applicationdefaultauthcode.html"

ETC_DIR = "/etc/colab-qwen"
ACCOUNTS_DIR = f"{ETC_DIR}/accounts"
INDEX_PATH = f"{ETC_DIR}/accounts.json"
ADC_LINK = f"{ETC_DIR}/adc.json"
PENDING_PATH = f"{ETC_DIR}/.oauth_pending.json"
RUNNING_ACC_PATH = "/run/colab-qwen-active-account"
LOCK_PATH = "/run/colab-qwen-accounts.lock"
COLAB_BIN = "/opt/colab-qwen/.venv/bin/colab"
SESSION_NAME = "qwen-uncensored"
DEFAULT_MIN_CU = 10.0


def _now_iso() -> str:
    return datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def _write_secure_json(path: str, data: dict) -> None:
    os.makedirs(os.path.dirname(path), mode=0o700, exist_ok=True)
    tmp = f"{path}.tmp.{os.getpid()}"
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        json.dump(data, f, indent=2, ensure_ascii=False)
        f.write("\n")
    os.chmod(tmp, 0o600)
    os.replace(tmp, path)


def _write_secure_text(path: str, text: str) -> None:
    tmp = f"{path}.tmp.{os.getpid()}"
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        f.write(text)
    os.chmod(tmp, 0o600)
    os.replace(tmp, path)


def _set_active_symlink(acc_id: str) -> None:
    target = f"accounts/{acc_id}.json"
    abs_target = f"{ACCOUNTS_DIR}/{acc_id}.json"
    if not os.path.exists(abs_target):
        raise FileNotFoundError(f"Credential missing: {abs_target}")
    tmp_link = f"{ADC_LINK}.tmp.{os.getpid()}"
    try:
        os.unlink(tmp_link)
    except FileNotFoundError:
        pass
    os.symlink(target, tmp_link)
    os.replace(tmp_link, ADC_LINK)


def _with_lock():
    fd = os.open(LOCK_PATH, os.O_CREAT | os.O_RDWR, 0o600)
    fcntl.flock(fd, fcntl.LOCK_EX)
    return fd


def _release_lock(fd: int) -> None:
    try:
        fcntl.flock(fd, fcntl.LOCK_UN)
    finally:
        os.close(fd)


def _cred_path(acc_id: str) -> str:
    return f"{ACCOUNTS_DIR}/{acc_id}.json"


def _sanitize_id(raw: str) -> str:
    s = re.sub(r"[^a-z0-9_-]+", "-", raw.lower()).strip("-_")
    return (s or "account")[:32]


def _service_state() -> str:
    p = subprocess.run(
        ["systemctl", "is-active", "colab-qwen.service"],
        text=True,
        capture_output=True,
    )
    return (p.stdout or "").strip() or "inactive"


def _read_running_account(svc_active: str | None = None) -> str | None:
    if svc_active is None:
        svc_active = _service_state()
    if svc_active not in ("active", "activating"):
        return None
    try:
        with open(RUNNING_ACC_PATH, "r", encoding="utf-8") as f:
            val = f.read().strip()
        return val or None
    except FileNotFoundError:
        return None


def _load_index() -> dict:
    if not os.path.exists(INDEX_PATH):
        return {"version": 1, "active": None, "auto_failover": True, "min_cu": DEFAULT_MIN_CU, "accounts": {}}
    with open(INDEX_PATH, "r", encoding="utf-8") as f:
        data = json.load(f)
    data.setdefault("version", 1)
    data.setdefault("active", None)
    data.setdefault("auto_failover", True)
    data.setdefault("min_cu", DEFAULT_MIN_CU)
    data.setdefault("accounts", {})
    return data


def _save_index(data: dict) -> None:
    _write_secure_json(INDEX_PATH, data)


def _fetch_email(creds: Credentials) -> str | None:
    try:
        sess = AuthorizedSession(creds)
        resp = sess.get("https://www.googleapis.com/oauth2/v3/userinfo", timeout=10)
        if resp.status_code == 200:
            return resp.json().get("email")
    except Exception:
        pass
    return None


def _fetch_sessions_for_cred(cred_path: str) -> tuple[str | None, str | None, str | None]:
    env = os.environ.copy()
    env["GOOGLE_APPLICATION_CREDENTIALS"] = cred_path
    try:
        p = subprocess.run(
            [COLAB_BIN, "--auth=adc", "sessions"],
            env=env,
            text=True,
            capture_output=True,
            timeout=20,
        )
        if p.returncode == 0:
            m = re.search(
                rf"\[{re.escape(SESSION_NAME)}\]\s+([^\s|]+)\s*\|\s*Hardware:\s*([^\s|]+)\s*\|\s*Shape:\s*([^\s|]+)",
                p.stdout or "",
            )
            if m:
                return m.group(1), m.group(2), m.group(3)
    except Exception:
        pass
    return None, None, None


def _derive_tier(eligible_gpus: list[str], balance: float | None) -> str:
    if "H100" in eligible_gpus:
        return "Ultra"
    if "A100" in eligible_gpus:
        if balance is not None and balance <= 0:
            return "Pro (无余额)"
        return "Pro / PAYG"
    return "Free (仅 T4)"


def _fetch_live_info(cred_path: str, fetch_email: bool = False) -> dict:
    info = {
        "cu_fetched": False,
        "auth_ok": False,
        "cu_balance": None,
        "usage_rate": None,
        "active_assignments": None,
        "eligible_gpus": [],
        "ineligible_gpus": [],
        "a100_eligible": False,
        "tier_hint": "未知",
        "session_id": None,
        "hardware": None,
        "shape": None,
        "error": "",
    }
    if not os.path.exists(cred_path):
        info["error"] = "凭据文件不存在"
        return info

    try:
        creds = Credentials.from_authorized_user_file(cred_path, scopes=SCOPES)
        if not creds.valid:
            creds.refresh(Request())
        if fetch_email:
            em = _fetch_email(creds)
            if em:
                info["email"] = em

        sess = AuthorizedSession(creds)
        headers = {
            ACCEPT_JSON_HEADER["key"]: ACCEPT_JSON_HEADER["value"],
            COLAB_CLIENT_AGENT_HEADER["key"]: COLAB_CLIENT_AGENT_HEADER["value"],
        }
        url = f"{Prod.domain}/tun/m/ccu-info?authuser=0"
        resp = sess.get(url, headers=headers, timeout=15)
        if resp.status_code != 200:
            info["auth_ok"] = resp.status_code not in (401, 403)
            info["error"] = f"ccu-info HTTP {resp.status_code}"
            return info

        raw = resp.text
        if raw.startswith(")]}'"):
            raw = raw.split("\n", 1)[1]
        ccu = json.loads(raw)

        bal = float(ccu.get("currentBalance", 0.0))
        rate = float(ccu.get("consumptionRateHourly", 0.0))
        cnt = int(ccu.get("assignmentsCount", 0))
        elig = list(ccu.get("eligibleGpus") or [])
        inelig = list(ccu.get("ineligibleGpus") or [])

        info.update({
            "cu_fetched": True,
            "auth_ok": True,
            "cu_balance": round(bal, 2),
            "usage_rate": round(rate, 2),
            "active_assignments": cnt,
            "eligible_gpus": elig,
            "ineligible_gpus": inelig,
            "a100_eligible": "A100" in elig,
            "tier_hint": _derive_tier(elig, bal),
        })

        if cnt > 0:
            sid, hw, shp = _fetch_sessions_for_cred(cred_path)
            info["session_id"] = sid
            info["hardware"] = hw
            info["shape"] = shp
    except Exception as exc:
        info["error"] = str(exc)[:140]
    return info


def _sorted_accounts(index: dict) -> list[tuple[str, dict]]:
    items = list(index.get("accounts", {}).items())
    items.sort(key=lambda kv: (int(kv[1].get("priority", 100)), kv[1].get("added_at", ""), kv[0]))
    return items


def cmd_migrate(_args) -> int:
    os.makedirs(ACCOUNTS_DIR, mode=0o700, exist_ok=True)
    os.chmod(ACCOUNTS_DIR, 0o700)
    lock_fd = _with_lock()
    try:
        index = _load_index()
        svc_active = _service_state()

        # Migrate legacy regular file /etc/colab-qwen/adc.json
        if os.path.exists(ADC_LINK) and not os.path.islink(ADC_LINK):
            with open(ADC_LINK, "r", encoding="utf-8") as f:
                cred_data = json.load(f)
            creds = Credentials.from_authorized_user_info(cred_data, scopes=SCOPES)
            if not creds.valid:
                creds.refresh(Request())
            email = _fetch_email(creds) or "primary"
            acc_id = _sanitize_id(email.split("@")[0])
            dest = _cred_path(acc_id)
            if not os.path.exists(dest):
                _write_secure_json(dest, cred_data)
            _set_active_symlink(acc_id)
            if acc_id not in index["accounts"]:
                index["accounts"][acc_id] = {
                    "email": email,
                    "label": email.split("@")[0],
                    "enabled": True,
                    "priority": 1,
                    "min_cu": None,
                    "added_at": _now_iso(),
                }
            if not index.get("active"):
                index["active"] = acc_id
            _save_index(index)
        elif not os.path.exists(INDEX_PATH) and os.path.islink(ADC_LINK):
            target = os.readlink(ADC_LINK)
            acc_id = os.path.splitext(os.path.basename(target))[0]
            live = _fetch_live_info(_cred_path(acc_id), fetch_email=True)
            email = live.get("email") or acc_id
            index["accounts"][acc_id] = {
                "email": email,
                "label": email.split("@")[0],
                "enabled": True,
                "priority": 1,
                "min_cu": None,
                "added_at": _now_iso(),
            }
            index["active"] = acc_id
            _save_index(index)
        elif not os.path.exists(INDEX_PATH):
            _save_index(index)

        if svc_active in ("active", "activating") and not os.path.exists(RUNNING_ACC_PATH) and index.get("active"):
            _write_secure_text(RUNNING_ACC_PATH, index["active"] + "\n")

        print(json.dumps({
            "ok": True,
            "active": index.get("active"),
            "account_count": len(index.get("accounts", {})),
            "adc_is_symlink": os.path.islink(ADC_LINK),
        }, ensure_ascii=False))
        return 0
    finally:
        _release_lock(lock_fd)


def cmd_list(args) -> int:
    index = _load_index()
    svc_active = _service_state()
    running_acc = _read_running_account(svc_active)
    active_id = index.get("active")
    ordered = _sorted_accounts(index)

    live_map: dict[str, dict] = {}
    if args.live and ordered:
        with ThreadPoolExecutor(max_workers=min(6, len(ordered))) as pool:
            futs = {acc_id: pool.submit(_fetch_live_info, _cred_path(acc_id), False) for acc_id, _ in ordered}
            for acc_id, fut in futs.items():
                live_map[acc_id] = fut.result()

    accounts_out = []
    total_cu = 0.0
    any_cu = False
    for acc_id, meta in ordered:
        live = live_map.get(acc_id, {})
        bal = live.get("cu_balance")
        if meta.get("enabled", True) and bal is not None and bal > 0:
            total_cu += bal
            any_cu = True
        elif bal is not None:
            any_cu = True
        is_running = (running_acc == acc_id) or (live.get("session_id") is not None)
        accounts_out.append({
            "id": acc_id,
            "email": meta.get("email", acc_id),
            "label": meta.get("label") or meta.get("email", acc_id).split("@")[0],
            "enabled": bool(meta.get("enabled", True)),
            "priority": int(meta.get("priority", 100)),
            "min_cu": meta.get("min_cu"),
            "added_at": meta.get("added_at", ""),
            "is_active": acc_id == active_id,
            "is_running": is_running,
            "cu_fetched": bool(live.get("cu_fetched", False)),
            "auth_ok": live.get("auth_ok", True),
            "cu_balance": bal,
            "usage_rate": live.get("usage_rate"),
            "active_assignments": live.get("active_assignments"),
            "eligible_gpus": live.get("eligible_gpus", []),
            "ineligible_gpus": live.get("ineligible_gpus", []),
            "a100_eligible": live.get("a100_eligible", False),
            "tier_hint": live.get("tier_hint", "未探测"),
            "session_id": live.get("session_id"),
            "hardware": live.get("hardware"),
            "shape": live.get("shape"),
            "error": live.get("error", ""),
        })

    out = {
        "active": active_id,
        "running_account": running_acc,
        "service_active": svc_active,
        "auto_failover": bool(index.get("auto_failover", True)),
        "min_cu": float(index.get("min_cu", DEFAULT_MIN_CU)),
        "total_cu": round(total_cu, 2) if any_cu else None,
        "accounts": accounts_out,
    }
    print(json.dumps(out, ensure_ascii=False))
    return 0


def _load_oauth_client_config() -> dict:
    res = resources.files("colab_cli").joinpath("oauth_config.json")
    return json.loads(res.read_text(encoding="utf-8"))


def cmd_auth_start(args) -> int:
    cfg = _load_oauth_client_config()
    flow = InstalledAppFlow.from_client_config(cfg, SCOPES, autogenerate_code_verifier=True)
    flow.redirect_uri = REMOTE_REDIRECT_URI
    auth_url, state = flow.authorization_url(
        prompt="consent",
        access_type="offline",
        token_usage="remote",
    )
    _write_secure_json(
        PENDING_PATH,
        {
            "code_verifier": flow.code_verifier,
            "state": state,
            "alias": args.alias or "",
            "label": args.label or "",
            "created_at": _now_iso(),
        },
    )
    print(json.dumps({"ok": True, "auth_url": auth_url}, ensure_ascii=False))
    return 0


def cmd_auth_finish(args) -> int:
    code = sys.stdin.read().strip()
    if not code:
        print(json.dumps({"ok": False, "error": "授权码为空"}, ensure_ascii=False))
        return 2
    # Allow user to accidentally paste the full redirect URL containing ?code=...
    if "code=" in code and code.startswith("http"):
        parsed = urllib.parse.urlparse(code)
        qs = urllib.parse.parse_qs(parsed.query)
        if qs.get("code"):
            code = qs["code"][0].strip()

    if not os.path.exists(PENDING_PATH):
        print(json.dumps({"ok": False, "error": "授权会话已过期，请重新点击打开授权页"}, ensure_ascii=False))
        return 2

    with open(PENDING_PATH, "r", encoding="utf-8") as f:
        pending = json.load(f)

    cfg = _load_oauth_client_config()
    flow = InstalledAppFlow.from_client_config(cfg, SCOPES, autogenerate_code_verifier=False)
    flow.redirect_uri = REMOTE_REDIRECT_URI
    flow.code_verifier = pending["code_verifier"]
    flow.oauth2session.scope = None
    try:
        flow.fetch_token(code=code)
    except Exception as exc:
        print(json.dumps({"ok": False, "error": f"授权码兑换失败：{str(exc)[:140]}"}, ensure_ascii=False))
        return 3

    creds = flow.credentials
    if not creds.refresh_token:
        print(json.dumps({"ok": False, "error": "未获取到 refresh_token，请重新授权"}, ensure_ascii=False))
        return 3

    email = _fetch_email(creds) or "unknown"
    alias = (args.alias or pending.get("alias") or "").strip()
    label = (args.label or pending.get("label") or "").strip()

    adc = {
        "type": "authorized_user",
        "client_id": creds.client_id,
        "client_secret": creds.client_secret,
        "refresh_token": creds.refresh_token,
        "scopes": list(creds.scopes or SCOPES),
        "token_uri": creds.token_uri,
    }

    lock_fd = _with_lock()
    try:
        os.makedirs(ACCOUNTS_DIR, mode=0o700, exist_ok=True)
        index = _load_index()

        # Reuse existing ID if the same email is re-authorized
        existing_id = None
        for aid, meta in index["accounts"].items():
            if meta.get("email", "").lower() == email.lower() and email != "unknown":
                existing_id = aid
                break

        if existing_id:
            acc_id = existing_id
            meta = index["accounts"][acc_id]
            if label:
                meta["label"] = label
            updated = True
        else:
            base = _sanitize_id(alias if alias else email.split("@")[0])
            acc_id = base
            n = 2
            while acc_id in index["accounts"]:
                acc_id = f"{base[:28]}-{n}"
                n += 1
            max_prio = max([int(m.get("priority", 0)) for m in index["accounts"].values()] or [0])
            index["accounts"][acc_id] = {
                "email": email,
                "label": label or email.split("@")[0],
                "enabled": True,
                "priority": max_prio + 1,
                "min_cu": None,
                "added_at": _now_iso(),
            }
            updated = False

        cred_file = _cred_path(acc_id)
        _write_secure_json(cred_file, adc)
        try:
            os.remove(PENDING_PATH)
        except FileNotFoundError:
            pass

        svc_active = _service_state()
        activated = False
        if not index.get("active") or (args.activate and svc_active not in ("active", "activating")):
            _set_active_symlink(acc_id)
            index["active"] = acc_id
            activated = True

        _save_index(index)
    finally:
        _release_lock(lock_fd)

    live = _fetch_live_info(cred_file, fetch_email=False)
    meta = index["accounts"][acc_id]
    summary = {
        "id": acc_id,
        "email": meta["email"],
        "label": meta["label"],
        "enabled": bool(meta.get("enabled", True)),
        "priority": int(meta.get("priority", 100)),
        "min_cu": meta.get("min_cu"),
        "added_at": meta.get("added_at", ""),
        "is_active": index.get("active") == acc_id,
        "is_running": False,
        "cu_fetched": bool(live.get("cu_fetched", False)),
        "auth_ok": live.get("auth_ok", False),
        "cu_balance": live.get("cu_balance"),
        "usage_rate": live.get("usage_rate"),
        "active_assignments": live.get("active_assignments"),
        "eligible_gpus": live.get("eligible_gpus", []),
        "ineligible_gpus": live.get("ineligible_gpus", []),
        "a100_eligible": live.get("a100_eligible", False),
        "tier_hint": live.get("tier_hint", "未知"),
        "session_id": live.get("session_id"),
        "hardware": live.get("hardware"),
        "shape": live.get("shape"),
        "error": live.get("error", ""),
    }
    print(json.dumps({"ok": True, "updated": updated, "activated": activated, "account": summary}, ensure_ascii=False))
    return 0


def _stop_session_for_cred(cred_path: str) -> None:
    if not os.path.exists(cred_path):
        return
    env = os.environ.copy()
    env["GOOGLE_APPLICATION_CREDENTIALS"] = cred_path
    subprocess.run([COLAB_BIN, "--auth=adc", "stop", "-s", SESSION_NAME], env=env, text=True, capture_output=True, timeout=60)


def cmd_switch(args) -> int:
    target_id = args.id
    lock_fd = _with_lock()
    try:
        index = _load_index()
        if target_id not in index["accounts"]:
            print(json.dumps({"ok": False, "error": "NOT_FOUND", "message": f"账号不存在：{target_id}"}, ensure_ascii=False))
            return 2

        svc_active = _service_state()
        running_acc = _read_running_account(svc_active)
        old_active = index.get("active")

        busy = svc_active in ("active", "activating") or running_acc is not None
        if not busy and old_active:
            sid, _, _ = _fetch_sessions_for_cred(_cred_path(old_active))
            if sid:
                busy = True
                running_acc = running_acc or old_active

        if busy and not args.stop_first:
            print(json.dumps({
                "ok": False,
                "error": "SERVICE_RUNNING",
                "message": "当前账号仍有运行中的 GPU 实例，请先停机或使用 --stop-first",
            }, ensure_ascii=False))
            return 10

        if busy and args.stop_first:
            subprocess.run(["systemctl", "stop", "colab-qwen.service"], text=True, capture_output=True, timeout=45)
            for candidate in dict.fromkeys([x for x in (running_acc, old_active) if x]):
                _stop_session_for_cred(_cred_path(candidate))
            try:
                os.remove(RUNNING_ACC_PATH)
            except FileNotFoundError:
                pass

        _set_active_symlink(target_id)
        index["active"] = target_id
        _save_index(index)
        meta = index["accounts"][target_id]
        print(json.dumps({
            "ok": True,
            "active": target_id,
            "email": meta.get("email"),
            "label": meta.get("label"),
            "stopped_previous": bool(busy),
        }, ensure_ascii=False))
        return 0
    finally:
        _release_lock(lock_fd)


def cmd_set(args) -> int:
    lock_fd = _with_lock()
    try:
        index = _load_index()
        if args.id not in index["accounts"]:
            print(json.dumps({"ok": False, "error": f"账号不存在：{args.id}"}, ensure_ascii=False))
            return 2
        meta = index["accounts"][args.id]
        if args.label is not None:
            meta["label"] = args.label.strip() or meta.get("email", args.id).split("@")[0]
        if args.enabled is not None:
            meta["enabled"] = args.enabled.lower() in ("true", "1", "yes", "on")
        if args.priority is not None:
            meta["priority"] = args.priority
        if args.min_cu is not None:
            meta["min_cu"] = None if args.min_cu < 0 else args.min_cu
        _save_index(index)
        print(json.dumps({"ok": True, "id": args.id, "meta": meta}, ensure_ascii=False))
        return 0
    finally:
        _release_lock(lock_fd)


def cmd_config(args) -> int:
    lock_fd = _with_lock()
    try:
        index = _load_index()
        if args.auto_failover is not None:
            index["auto_failover"] = args.auto_failover.lower() in ("true", "1", "yes", "on")
        if args.min_cu is not None:
            index["min_cu"] = max(0.0, float(args.min_cu))
        _save_index(index)
        print(json.dumps({
            "ok": True,
            "auto_failover": index["auto_failover"],
            "min_cu": index["min_cu"],
        }, ensure_ascii=False))
        return 0
    finally:
        _release_lock(lock_fd)


def cmd_remove(args) -> int:
    target_id = args.id
    lock_fd = _with_lock()
    try:
        index = _load_index()
        if target_id not in index["accounts"]:
            print(json.dumps({"ok": False, "error": f"账号不存在：{target_id}"}, ensure_ascii=False))
            return 2

        svc_active = _service_state()
        running_acc = _read_running_account(svc_active)
        if running_acc == target_id or (svc_active in ("active", "activating") and index.get("active") == target_id):
            print(json.dumps({"ok": False, "error": "该账号当前正在运行 GPU 实例，请先停机或切换到其他账号"}, ensure_ascii=False))
            return 10

        sid, _, _ = _fetch_sessions_for_cred(_cred_path(target_id))
        if sid:
            print(json.dumps({"ok": False, "error": f"该账号名下仍有活跃会话 {sid}，请先停机"}, ensure_ascii=False))
            return 10

        if len(index["accounts"]) <= 1 and svc_active in ("active", "activating"):
            print(json.dumps({"ok": False, "error": "服务运行中，不能移除最后一个账号"}, ensure_ascii=False))
            return 10

        del index["accounts"][target_id]
        try:
            os.remove(_cred_path(target_id))
        except FileNotFoundError:
            pass

        if index.get("active") == target_id:
            remaining = _sorted_accounts(index)
            next_id = next((aid for aid, m in remaining if m.get("enabled", True)), remaining[0][0] if remaining else None)
            index["active"] = next_id
            if next_id:
                _set_active_symlink(next_id)
            else:
                try:
                    os.unlink(ADC_LINK)
                except FileNotFoundError:
                    pass

        _save_index(index)
        print(json.dumps({"ok": True, "removed": target_id, "active": index.get("active")}, ensure_ascii=False))
        return 0
    finally:
        _release_lock(lock_fd)


def cmd_stop_all(_args) -> int:
    subprocess.run(["systemctl", "stop", "colab-qwen.service"], text=True, capture_output=True, timeout=45)
    index = _load_index()
    running_acc = None
    try:
        with open(RUNNING_ACC_PATH, "r", encoding="utf-8") as f:
            running_acc = f.read().strip() or None
    except FileNotFoundError:
        pass

    candidates = []
    for aid in [running_acc, index.get("active")]:
        if aid and aid not in candidates and aid in index["accounts"]:
            candidates.append(aid)

    stopped = []
    for aid in candidates:
        _stop_session_for_cred(_cred_path(aid))
        stopped.append(aid)

    # Also ensure no other account holds a leftover qwen-uncensored assignment
    others = [aid for aid in index["accounts"] if aid not in candidates]
    if others:
        def _check_and_stop(aid: str):
            cp = _cred_path(aid)
            sid, _, _ = _fetch_sessions_for_cred(cp)
            if sid:
                _stop_session_for_cred(cp)
                return aid
            return None
        with ThreadPoolExecutor(max_workers=min(4, len(others))) as pool:
            for res in pool.map(_check_and_stop, others):
                if res:
                    stopped.append(res)

    try:
        os.remove(RUNNING_ACC_PATH)
    except FileNotFoundError:
        pass

    print(json.dumps({"ok": True, "stopped_accounts": stopped}, ensure_ascii=False))
    return 0


def _read_config_gpu() -> str:
    cfg_path = "/etc/colab-qwen/config.env"
    if os.path.exists(cfg_path):
        try:
            with open(cfg_path, "r", encoding="utf-8") as f:
                for line in f:
                    s = line.strip()
                    if s.startswith("GPU_TYPE="):
                        val = s.split("=", 1)[1].strip().upper()
                        if val in ("H100", "A100", "G4", "L4", "T4"):
                            return val
        except Exception:
            pass
    return "A100"


def cmd_select_for_start(args) -> int:
    req_gpu = (getattr(args, "gpu", None) or _read_config_gpu()).strip().upper()
    lock_fd = _with_lock()
    try:
        index = _load_index()
        ordered = _sorted_accounts(index)
        if not ordered:
            print(json.dumps({"ok": False, "error": "账号池为空，请先添加 Google 账号"}, ensure_ascii=False))
            return 3

        global_min = float(index.get("min_cu", DEFAULT_MIN_CU))
        active_id = index.get("active")
        auto_failover = bool(index.get("auto_failover", True))

        # Probe all accounts in parallel so decision is fast & complete
        with ThreadPoolExecutor(max_workers=min(6, len(ordered))) as pool:
            futs = {aid: pool.submit(_fetch_live_info, _cred_path(aid), False) for aid, _ in ordered}
            live_map = {aid: fut.result() for aid, fut in futs.items()}

        def _eligible(aid: str) -> tuple[bool, str]:
            meta = index["accounts"][aid]
            live = live_map[aid]
            req_cu = float(meta["min_cu"]) if meta.get("min_cu") is not None else global_min
            if not live["auth_ok"]:
                return False, live.get("error") or "凭据失效"
            if live.get("session_id"):
                return True, "已有运行中会话"
            elig = live.get("eligible_gpus") or []
            if req_gpu not in elig:
                return False, f"该账号无 {req_gpu} 权限（可用：{','.join(elig) or '无'}）"
            bal = live.get("cu_balance")
            if bal is not None and bal < req_cu:
                return False, f"CU 余额 {bal:.2f} 低于下限 {req_cu:.2f}"
            return True, "可用"

        chosen = None
        switched_from = None
        reasons = {}

        # 1. Check currently active account first
        if active_id and active_id in index["accounts"]:
            ok, why = _eligible(active_id)
            reasons[active_id] = why
            # If active account already owns a live session, always keep it
            if live_map[active_id].get("session_id") or (index["accounts"][active_id].get("enabled", True) and ok):
                chosen = active_id

        # 2. Auto-failover if active was ineligible/disabled and failover is enabled
        if chosen is None and auto_failover:
            candidates = []
            for aid, meta in ordered:
                if aid == active_id:
                    continue
                if not meta.get("enabled", True):
                    reasons[aid] = "已禁用"
                    continue
                ok, why = _eligible(aid)
                reasons[aid] = why
                if ok:
                    bal = live_map[aid].get("cu_balance") or 0.0
                    candidates.append((int(meta.get("priority", 100)), -bal, aid))
            if candidates:
                candidates.sort()
                chosen = candidates[0][2]
                switched_from = active_id
                _set_active_symlink(chosen)
                index["active"] = chosen
                _save_index(index)

        if chosen is None:
            print(json.dumps({"ok": False, "error": "没有满足条件的可用账号", "reasons": reasons}, ensure_ascii=False))
            return 4

        live = live_map[chosen]
        meta = index["accounts"][chosen]
        _write_secure_text(RUNNING_ACC_PATH, chosen + "\n")
        print(json.dumps({
            "ok": True,
            "selected": chosen,
            "switched_from": switched_from,
            "required_gpu": req_gpu,
            "eligible_gpus": live.get("eligible_gpus", []),
            "email": meta.get("email"),
            "label": meta.get("label"),
            "cu_balance": live.get("cu_balance"),
            "tier_hint": live.get("tier_hint"),
            "min_cu": float(meta["min_cu"]) if meta.get("min_cu") is not None else global_min,
        }, ensure_ascii=False))
        return 0
    finally:
        _release_lock(lock_fd)


def main() -> int:
    p = argparse.ArgumentParser(description="Manage multi-account Colab pool")
    sub = p.add_subparsers(dest="cmd", required=True)

    sub.add_parser("migrate")

    p_list = sub.add_parser("list")
    p_list.add_argument("--live", action="store_true")

    p_as = sub.add_parser("auth-start")
    p_as.add_argument("--alias", default="")
    p_as.add_argument("--label", default="")

    p_af = sub.add_parser("auth-finish")
    p_af.add_argument("--alias", default="")
    p_af.add_argument("--label", default="")
    p_af.add_argument("--activate", action="store_true")

    p_sw = sub.add_parser("switch")
    p_sw.add_argument("id")
    p_sw.add_argument("--stop-first", action="store_true")

    p_set = sub.add_parser("set")
    p_set.add_argument("id")
    p_set.add_argument("--label", default=None)
    p_set.add_argument("--enabled", default=None)
    p_set.add_argument("--priority", type=int, default=None)
    p_set.add_argument("--min-cu", type=float, default=None)

    p_cfg = sub.add_parser("config")
    p_cfg.add_argument("--auto-failover", default=None)
    p_cfg.add_argument("--min-cu", type=float, default=None)

    p_rm = sub.add_parser("remove")
    p_rm.add_argument("id")

    sub.add_parser("stop-all")
    p_sfs = sub.add_parser("select-for-start")
    p_sfs.add_argument("--gpu", default=None)

    args = p.parse_args()
    dispatch = {
        "migrate": cmd_migrate,
        "list": cmd_list,
        "auth-start": cmd_auth_start,
        "auth-finish": cmd_auth_finish,
        "switch": cmd_switch,
        "set": cmd_set,
        "config": cmd_config,
        "remove": cmd_remove,
        "stop-all": cmd_stop_all,
        "select-for-start": cmd_select_for_start,
    }
    return dispatch[args.cmd](args)


if __name__ == "__main__":
    raise SystemExit(main())
