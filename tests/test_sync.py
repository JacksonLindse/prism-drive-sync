import gzip
import json
import os
import shutil
import subprocess
import sys
import tempfile
import io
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
    s.valid("世界 & save/region-1.mca")
    for unsafe_component in (
        "con",
        "aux.txt",
        "COM1",
        "LPT9.log",
        "bad.",
        "bad ",
        "bad*name",
        "bad?name",
        "bad|name",
    ):
        blocked(lambda name=unsafe_component: s.valid(name))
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
    unicode_region = "世界 & Save/region-2.mca"
    (x.world / unicode_region).parent.mkdir(parents=True)
    (x.world / unicode_region).write_bytes(b"unicode-path")
    shutil.copytree(x.world, a / "original")
    if os.name == "nt":
        import msvcrt

        game_lock = x.world / "session.lock"
        with game_lock.open("w+b") as stream:
            msvcrt.locking(stream.fileno(), msvcrt.LK_NBLCK, 1)
            blocked(lambda: s.check_world_closed(x.world))
        s.check_world_closed(x.world)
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
    from unittest.mock import patch

    swap = root / "separate game volume"
    swap.mkdir()
    with patch.object(s, "swap_directory", return_value=swap):
        x.pre()
    assert any(swap.glob("previous-*"))
    assert (
        (x.world / region).read_bytes() == b"new"
        and (x.world / cache).read_bytes() == b"cache"
        and not (x.world / "other.mca").exists()
        and (x.world / unicode_region).read_bytes() == b"unicode-path"
    )
    x.finish()
    x.pre()
    interrupted = s.read(x.lock)
    interrupted_old = x.home / "previous-interrupted"
    x.world.rename(interrupted_old)
    interrupted.update(old=str(interrupted_old), phase="swap")
    s.save(x.lock, interrupted)
    x.finish(True)
    assert x.world.is_dir() and not x.lock.exists()
    assert (x.world / unicode_region).read_bytes() == b"unicode-path"

    class Pipe:
        def __init__(self):
            self.lines = []
            self.closed = False

        def write(self, line):
            self.lines.append(line)

        def flush(self):
            pass

        def close(self):
            self.closed = True

    class Popup:
        def __init__(self):
            self.stdin = Pipe()

    popup = Popup()
    old_vault, old_drive = s.Vault, s.Drive
    old_popen = subprocess.Popen
    had_detached = hasattr(subprocess, "DETACHED_PROCESS")
    had_group = hasattr(subprocess, "CREATE_NEW_PROCESS_GROUP")
    old_detached = getattr(subprocess, "DETACHED_PROCESS", None)
    old_group = getattr(subprocess, "CREATE_NEW_PROCESS_GROUP", None)

    class FailedVault:
        def __init__(self, *args):
            pass

        def finish(self, progress=None):
            raise RuntimeError("fixture sync failure")

    try:
        s.Vault = FailedVault
        s.Drive = lambda: object()
        launched = []

        def fake_popen(args, **kwargs):
            launched.append(args[0])
            return popup

        subprocess.Popen = fake_popen
        subprocess.DETACHED_PROCESS = 0
        subprocess.CREATE_NEW_PROCESS_GROUP = 0
        with patch.object(sys, "executable", str(root / "python.exe")):
            blocked(lambda: s.finish_post(x.world))
        assert launched == [root / "python.exe"]
        status = json.loads(popup.stdin.lines[-1])
        assert status[3] == "error" and "stopped" in status[0].lower()
        assert popup.stdin.closed
    finally:
        s.Vault, s.Drive, subprocess.Popen = old_vault, old_drive, old_popen
        if had_detached:
            subprocess.DETACHED_PROCESS = old_detached
        else:
            del subprocess.DETACHED_PROCESS
        if had_group:
            subprocess.CREATE_NEW_PROCESS_GROUP = old_group
        else:
            del subprocess.CREATE_NEW_PROCESS_GROUP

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
