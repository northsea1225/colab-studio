#!/usr/bin/env python3
"""Two-step non-blocking OAuth helper writing standard ADC authorized_user JSON."""

import argparse
from importlib import resources
import json
import os
import sys

import google.auth
from google.auth.transport.requests import Request
from google_auth_oauthlib.flow import InstalledAppFlow

SCOPES = [
    "openid",
    "https://www.googleapis.com/auth/cloud-platform",
    "https://www.googleapis.com/auth/userinfo.email",
    "https://www.googleapis.com/auth/colaboratory",
]
REMOTE_REDIRECT_URI = "https://sdk.cloud.google.com/applicationdefaultauthcode.html"
PENDING_PATH = "/etc/colab-qwen/.oauth_pending.json"
ADC_PATH = "/etc/colab-qwen/adc.json"


def _load_client_config() -> dict:
    res = resources.files("colab_cli").joinpath("oauth_config.json")
    return json.loads(res.read_text(encoding="utf-8"))


def _write_secure_json(path: str, data: dict) -> None:
    tmp = f"{path}.tmp"
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        json.dump(data, f, indent=2)
        f.write("\n")
    os.chmod(tmp, 0o600)
    os.replace(tmp, path)


def cmd_start() -> int:
    cfg = _load_client_config()
    flow = InstalledAppFlow.from_client_config(cfg, SCOPES, autogenerate_code_verifier=True)
    flow.redirect_uri = REMOTE_REDIRECT_URI
    auth_url, state = flow.authorization_url(
        prompt="consent",
        access_type="offline",
        token_usage="remote",
    )
    _write_secure_json(
        PENDING_PATH,
        {"code_verifier": flow.code_verifier, "state": state},
    )
    print(auth_url)
    return 0


def cmd_finish(code_file: str | None) -> int:
    if code_file:
        with open(code_file, "r", encoding="utf-8") as f:
            code = f.read().strip()
    else:
        code = sys.stdin.read().strip()

    if not code:
        print("ERROR: empty authorization code", file=sys.stderr)
        return 2

    with open(PENDING_PATH, "r", encoding="utf-8") as f:
        pending = json.load(f)

    cfg = _load_client_config()
    flow = InstalledAppFlow.from_client_config(cfg, SCOPES, autogenerate_code_verifier=False)
    flow.redirect_uri = REMOTE_REDIRECT_URI
    flow.code_verifier = pending["code_verifier"]
    flow.oauth2session.scope = None
    flow.fetch_token(code=code)
    creds = flow.credentials

    if not creds.refresh_token:
        print("ERROR: no refresh_token returned; retry with prompt=consent", file=sys.stderr)
        return 3

    adc = {
        "type": "authorized_user",
        "client_id": creds.client_id,
        "client_secret": creds.client_secret,
        "refresh_token": creds.refresh_token,
        "scopes": list(creds.scopes or SCOPES),
        "token_uri": creds.token_uri,
    }
    _write_secure_json(ADC_PATH, adc)
    try:
        os.remove(PENDING_PATH)
    except FileNotFoundError:
        pass

    os.environ["GOOGLE_APPLICATION_CREDENTIALS"] = ADC_PATH
    loaded, _ = google.auth.default(scopes=SCOPES)
    loaded.refresh(Request())
    if not loaded.valid:
        print("ERROR: loaded ADC credentials failed validation", file=sys.stderr)
        return 4

    print("AUTH OK")
    return 0


def main() -> int:
    parser = argparse.ArgumentParser()
    sub = parser.add_subparsers(dest="cmd", required=True)
    sub.add_parser("start")
    fin = sub.add_parser("finish")
    fin.add_argument("--code-file", default=None)
    args = parser.parse_args()
    if args.cmd == "start":
        return cmd_start()
    return cmd_finish(args.code_file)


if __name__ == "__main__":
    raise SystemExit(main())
