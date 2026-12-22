"""Exercise real loopback HTTP and mock only the external token endpoint."""

import base64
import hashlib
import io
import json
import queue
import socket
import sys
import tempfile
import threading
from http.client import HTTPConnection
from pathlib import Path
from unittest.mock import patch
from urllib.parse import parse_qs, urlsplit

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import drive_auth as auth


def test_callback():
    urls = queue.Queue()
    result = queue.Queue()

    def capture(value, **kwargs):
        if value.startswith("https://"):
            urls.put(parse_qs(urlsplit(value).query))

    def exchange(url, body, **kwargs):
        form = parse_qs(body.decode())
        assert url == "https://oauth2.googleapis.com/token"
        assert form["redirect_uri"] == params["redirect_uri"]
        assert form["code"] == ["fixture"]
        digest = hashlib.sha256(form["code_verifier"][0].encode()).digest()
        assert (
            base64.urlsafe_b64encode(digest).decode().rstrip("=")
            == params["code_challenge"][0]
        )
        return io.BytesIO(
            json.dumps(
                dict(
                    scope=auth.SCOPE,
                    access_token="fake",
                    refresh_token="fake",
                    expires_in=3600,
                    token_type="Bearer",
                )
            ).encode()
        )

    def run():
        result.put(auth.authorize(dict(client_id="fixture", client_secret="fixture")))

    with (
        socket.socket() as blocker,
        patch("builtins.print", capture),
        patch.object(auth, "urlopen", exchange),
    ):
        try:
            blocker.bind(("127.0.0.1", 53682))
            blocker.listen()
        except OSError:
            pass  # Already reserved or occupied.
        worker = threading.Thread(target=run, daemon=True)
        worker.start()
        params = urls.get(timeout=10)
        callback = urlsplit(params["redirect_uri"][0])
        assert callback.hostname == "127.0.0.1" and callback.port != 53682
        assert params["scope"] == [auth.SCOPE]
        for state, status in [("wrong", 400), (params["state"][0], 200)]:
            conn = HTTPConnection(callback.hostname, callback.port, timeout=5)
            conn.request("GET", "/?code=fixture&state=" + state)
            assert conn.getresponse().status == status
            conn.close()
        worker.join(timeout=10)
        assert result.get_nowait()["access_token"] == "fake"


def test_preserve_config():
    with tempfile.TemporaryDirectory() as folder:
        home = Path(folder)
        client = home / "test.json"
        client.write_text(
            json.dumps(
                {
                    "installed": {
                        "client_id": "fixture.apps.googleusercontent.com",
                        "client_secret": "fixture",
                    }
                }
            )
        )
        (home / "drive.conf").write_text("original")
        with (
            patch.object(auth, "authorize", return_value={}),
            patch.object(auth.subprocess, "run", side_effect=OSError()),
        ):
            try:
                auth.configure(home, client)
            except OSError:
                pass
            else:
                raise AssertionError("Must fail if rclone rejects the config")
        assert (home / "drive.conf").read_text() == "original"


test_callback()
test_preserve_config()
print("OAuth loopback and credential preservation tests passed")
