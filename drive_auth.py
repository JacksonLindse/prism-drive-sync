"""Google Desktop OAuth for personal clients on an OS-selected loopback port."""

import base64
import datetime
import hashlib
import json
import os
import re
import secrets
import subprocess
import sys
import tempfile
import time
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlencode, urlsplit
from urllib.request import urlopen

SCOPE = "https://www.googleapis.com/auth/drive.file"


class Callback(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass  # Authorization codes must never reach the console or logs.

    def do_GET(self):
        parsed = urlsplit(self.path)
        query = parse_qs(parsed.query)
        state = query.get("state", [""])[0]
        if (
            self.headers.get("Host") != self.server.server_address_string
            or parsed.path != "/"
            or not secrets.compare_digest(state.encode(), self.server.state.encode())
        ):
            self.send_error(400, "Invalid callback")
            return
        self.server.code = query.get("code", [""])[0]
        self.send_response(200)
        self.send_header("Content-Type", "text/plain; charset=UTF-8")
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(b"Return to Prism Drive Sync setup to check the result.")


def authorize(client):
    verifier = secrets.token_urlsafe(64)
    challenge = base64.urlsafe_b64encode(hashlib.sha256(verifier.encode()).digest())
    with HTTPServer(("127.0.0.1", 0), Callback) as server:
        server.server_address_string = f"127.0.0.1:{server.server_port}"
        redirect = "http://" + server.server_address_string + "/"
        server.state = secrets.token_urlsafe(32)
        server.code = None
        server.timeout = 1
        params = dict(
            client_id=client["client_id"],
            redirect_uri=redirect,
            response_type="code",
            scope=SCOPE,
            access_type="offline",
            prompt="consent",
            state=server.state,
            code_challenge_method="S256",
            code_challenge=challenge.decode().rstrip("="),
        )
        print("Open in your browser on this PC within five minutes:", flush=True)
        print(
            "https://accounts.google.com/o/oauth2/v2/auth?" + urlencode(params),
            flush=True,
        )
        deadline = time.monotonic() + 300
        while server.code is None and time.monotonic() < deadline:
            server.handle_request()
        if not server.code:
            raise RuntimeError("Sign-in cancelled or timed out")
        data = dict(
            client_id=client["client_id"],
            client_secret=client["client_secret"],
            redirect_uri=redirect,
            code=server.code,
            code_verifier=verifier,
            grant_type="authorization_code",
        )
    with urlopen(
        "https://oauth2.googleapis.com/token", urlencode(data).encode(), timeout=45
    ) as reply:
        token = json.load(reply)
    if not token.get("refresh_token") or SCOPE not in token.get("scope", "").split():
        raise RuntimeError("Missing permission or offline access")
    expiry = datetime.datetime.now(datetime.timezone.utc) + datetime.timedelta(
        seconds=token["expires_in"]
    )
    return dict(
        access_token=token["access_token"],
        refresh_token=token["refresh_token"],
        token_type=token["token_type"],
        expiry=expiry.isoformat(),
    )


def configure(home, client_path):
    client = json.loads(client_path.read_text(encoding="utf-8-sig"))["installed"]
    if not re.fullmatch(
        r"[\w-]+\.apps\.googleusercontent\.com", client["client_id"]
    ) or not re.fullmatch(r"[\w-]+", client["client_secret"]):
        raise ValueError("Invalid desktop client")
    token = authorize(client)
    with tempfile.TemporaryDirectory(dir=home) as tmp:
        cfg = Path(tmp) / "drive.conf"
        cfg.write_text(
            "[vault]\ntype = drive\nscope = drive.file\n"
            f"client_id = {client['client_id']}\nclient_secret = {client['client_secret']}\n"
            f"token = {json.dumps(token)}\n",
            encoding="utf-8",
        )
        subprocess.run(
            [
                home / "rclone.exe",
                "about",
                "vault:",
                "--config",
                cfg,
                "--json",
                "--retries",
                "1",
            ],
            capture_output=True,
            check=True,
            timeout=90,
        )
        os.replace(cfg, home / "drive.conf")


if __name__ == "__main__":
    try:
        configure(Path(sys.argv[1]), Path(sys.argv[2]))
    except Exception:
        sys.exit(
            "Google sign-in failed. Check the Desktop app JSON, test user and Drive API access. Existing configuration kept."
        )
