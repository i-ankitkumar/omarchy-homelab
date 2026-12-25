#!/usr/bin/env python3
"""Bridge Alertmanager webhooks to Telegram.

Alertmanager's webhook payload is a list of alerts; Telegram wants a single
message. This relay flattens, formats, and forwards. It is intentionally
small and dependency-free so the container is just python:alpine.

With RELAY_DRY_RUN=1 (the default) it accepts and logs webhooks without
calling Telegram, so the alerting chain can be verified end to end before a
bot token exists.
"""
from __future__ import annotations

import json
import os
import sys
import urllib.error
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

TOKEN = os.environ.get("TELEGRAM_BOT_TOKEN", "").strip()
CHAT_ID = os.environ.get("TELEGRAM_CHAT_ID", "").strip()
PORT = int(os.environ.get("RELAY_PORT", "9099"))
DRY_RUN = os.environ.get("RELAY_DRY_RUN", "1").strip() not in ("0", "false", "no", "")

SEVERITY_ICON = {"critical": "[CRIT]", "warning": "[WARN]", "info": "[INFO]"}


def log(msg: str) -> None:
    print(f"[relay] {msg}", file=sys.stderr, flush=True)


def format_alerts(payload: dict) -> str:
    alerts = payload.get("alerts") or []
    if not alerts:
        return "Alertmanager sent an empty alert batch."

    status = payload.get("status", "unknown")
    lines = [f"homelab alert: {status} ({len(alerts)})", ""]

    for a in alerts[:10]:
        labels = a.get("labels") or {}
        annotations = a.get("annotations") or {}
        sev = labels.get("severity", "info")
        icon = SEVERITY_ICON.get(sev, "[ALERT]")
        name = labels.get("alertname", "unknown")
        instance = labels.get("instance") or labels.get("job") or ""
        summary = annotations.get("summary") or annotations.get("description") or ""

        head = f"{icon} {name}"
        if instance:
            head += f" on {instance}"
        lines.append(head)
        if summary:
            lines.append(f"  {summary}")
        if a.get("status") == "resolved":
            lines.append("  resolved")

    if len(alerts) > 10:
        lines.append(f"...and {len(alerts) - 10} more")
    return "\n".join(lines)


def send_telegram(text: str) -> tuple[bool, str]:
    if DRY_RUN:
        log("DRY_RUN, not sending to Telegram")
        return True, "dry-run"
    if not TOKEN or not CHAT_ID:
        return False, "TELEGRAM_BOT_TOKEN/TELEGRAM_CHAT_ID not set"

    url = f"https://api.telegram.org/bot{TOKEN}/sendMessage"
    body = json.dumps({"chat_id": CHAT_ID, "text": text}).encode()
    req = urllib.request.Request(
        url, data=body, headers={"Content-Type": "application/json"}, method="POST"
    )
    try:
        with urllib.request.urlopen(req, timeout=10) as resp:
            return resp.status == 200, f"HTTP {resp.status}"
    except urllib.error.HTTPError as e:
        # Never echo the token, only the status.
        return False, f"HTTP {e.code}"
    except Exception as e:  # noqa: BLE001
        return False, f"{type(e).__name__}: {e}"


class Handler(BaseHTTPRequestHandler):
    def _reply(self, code: int, obj: dict) -> None:
        raw = json.dumps(obj).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(raw)))
        self.end_headers()
        self.wfile.write(raw)

    def do_GET(self) -> None:  # noqa: N802
        if self.path.startswith("/healthz"):
            self._reply(200, {"ok": True, "dry_run": DRY_RUN, "configured": bool(TOKEN and CHAT_ID)})
        else:
            self._reply(404, {"error": "not found"})

    def do_POST(self) -> None:  # noqa: N802
        length = int(self.headers.get("Content-Length") or 0)
        raw = self.rfile.read(length) if length else b"{}"
        try:
            payload = json.loads(raw or b"{}")
        except json.JSONDecodeError:
            self._reply(400, {"error": "invalid json"})
            return

        text = format_alerts(payload)
        ok, detail = send_telegram(text)
        log(f"forwarded={ok} detail={detail}")
        # Alertmanager retries on non-2xx, so only 5xx on a real send failure.
        self._reply(200 if ok else 502, {"forwarded": ok, "detail": detail})

    def log_message(self, fmt: str, *args) -> None:  # noqa: A002
        log(fmt % args)


if __name__ == "__main__":
    log(f"listening on 0.0.0.0:{PORT} dry_run={DRY_RUN} configured={bool(TOKEN and CHAT_ID)}")
    ThreadingHTTPServer(("0.0.0.0", PORT), Handler).serve_forever()
