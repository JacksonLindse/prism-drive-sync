import gzip
import io
import json
import os
import shutil
import sys
import tempfile
import urllib.error
import uuid
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import sync as s


class Reply(io.BytesIO):
    def __init__(self, data, headers=None):
        self.headers = headers or {}
        super().__init__(data if isinstance(data, bytes) else s.dump(data))


store = {}
sessions = {}


def request(req, timeout):
    u = req.full_url
    if u.startswith(s.API + "/generateIds"):
        return Reply({"ids": [uuid.uuid4().hex]})
    if u.startswith(s.UPLOAD + "?uploadType=resumable"):
        i = json.loads(req.data)["id"]
        sessions[i] = json.loads(req.data)
        return Reply(
            {}, dict(Location="https://www.googleapis.com/upload/session/" + i)
        )
    if u.startswith("https://www.googleapis.com/upload/session/"):
        i = u.split("/")[-1]
        store[i] = (dict(sessions.pop(i), sha256Checksum=s.sha(req.data)), req.data)
        return Reply(store[i][0])
    if u == s.API:
        obj = json.loads(req.data)
        i = obj["id"]
        if i in store:
            raise urllib.error.HTTPError(u, 409, "conflict", None, None)
        store[i] = (obj, None)
        return Reply(obj)
    i = u.split("?")[0].split("/")[-1]
    obj, data = store[i]
    if req.method == "PATCH":
        obj.update(json.loads(req.data))
    return Reply(data if "alt=media" in u else obj)


s.http.urlopen = request


class D(s.Drive):
    def refresh(self, old):
        self.token = "dummy"


with tempfile.TemporaryDirectory() as p:
    a = Path(p) / "a"
    b = Path(p) / "b"
    a.mkdir()
    b.mkdir()
    s.ROOT = a
    x = s.Vault(D(), a, a / "world")
    y = s.Vault(D(), b, b / "world")
    x.world.mkdir()
    (x.world / "level.dat").write_bytes(gzip.compress(b"\x0atest"))
    (x.world / "r.1.mca").write_bytes(os.urandom(6000000))
    shutil.copytree(x.world, a / "original")
    x.seed()
    shutil.copy2(x.link, y.link)
    x.pre()
    try:
        y.pre()
    except RuntimeError as e:
        assert str(e).startswith("World locked")
    else:
        raise Exception("lock failure")
    x.finish()
    y.pre()
    assert s.scan(x.world) == s.scan(y.world)
    y.finish()
    print("mock API test passed")


secret = "fixture-access-token-must-not-leak"
drive = D()
drive.token = secret
original_urlopen = s.http.urlopen


def forbidden(req, timeout):
    assert req.get_header("Authorization") == "Bearer " + secret
    raise urllib.error.HTTPError(req.full_url, 403, "fixture forbidden", None, None)


s.http.urlopen = forbidden
try:
    try:
        drive.call(s.API + "/fixture")
    except urllib.error.HTTPError as error:
        assert secret not in str(error)
    else:
        raise Exception("expected simulated authorization failure")
finally:
    s.http.urlopen = original_urlopen
print("simulated API errors do not expose authorization headers")
