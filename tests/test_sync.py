import gzip
import os
import shutil
import sys
import tempfile
import uuid
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import sync as s


class Fake:
    def __init__(self):
        self.cloud = {}
        self.fail = False
        self.corrupt = False

    def new(self):
        return uuid.uuid4().hex

    def create(self, i, name, parent=None, desc=None, data=None, folder=False):
        if self.fail and data:
            raise OSError("connection lost")
        if i in self.cloud and self.cloud[i] != desc:
            raise RuntimeError("World locked")
        self.cloud[i] = data if data else desc

    def head(self, i):
        return self.cloud[i]

    def fetch(self, i):
        return b"bad" if self.corrupt else self.cloud[i]

    def update(self, i, h):
        self.cloud[i] = h


def blocked(fn):
    try:
        fn()
    except (RuntimeError, OSError):
        return
    raise Exception("did not block")


with tempfile.TemporaryDirectory() as t:
    root = Path(t)
    s.ROOT = root
    a = root / "pc"
    b = root / "lap"
    a.mkdir()
    b.mkdir()
    d = Fake()
    x = s.Vault(d, a, a / "world")
    y = s.Vault(d, b, b / "world")
    x.world.mkdir()
    (x.world / "level.dat").write_bytes(gzip.compress(b"\x0atest"))
    region = "r.1.mca"
    (x.world / region).write_bytes(os.urandom(65537))
    (x.world / "other.mca").write_bytes(b"foo")
    cache = "DistantHorizons.sqlite"
    (x.world / cache).write_bytes(b"cache")
    shutil.copytree(x.world, a / "original")
    x.seed()
    shutil.copy2(x.link, y.link)
    x.pre()
    blocked(y.pre)
    blocked(x.pre)
    x.finish()
    y.pre()
    assert not (y.world / cache).exists()
    (y.world / region).write_bytes(b"new")
    (y.world / "other.mca").unlink()
    d.fail = True
    blocked(y.finish)
    blocked(x.pre)
    d.fail = False
    y.finish(True)
    d.corrupt = True
    blocked(x.pre)
    d.corrupt = False
    x.finish(True)
    x.pre()
    assert (
        (x.world / region).read_bytes() == b"new"
        and (x.world / cache).read_bytes() == b"cache"
        and not (x.world / "other.mca").exists()
    )
    x.finish()
    (y.world / region).write_bytes(b"unknown")
    blocked(y.pre)
    for k in (
        "../x",
        "bad/../test",
        "C:/test",
        "\\bad",
        "file:streams",
        "/abs",
        "b./x",
        "con",
    ):
        blocked(lambda: s.valid(k))
    print("All offline checks passed")
