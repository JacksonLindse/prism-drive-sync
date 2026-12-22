"""Local Prism hooks for one Minecraft world. Standard library only."""

import configparser
import datetime
import gzip
import hashlib
import json
import os
import shutil
import subprocess
import sys
import threading
import time
import urllib.error as errors
import urllib.request as http
import uuid
import zlib
from concurrent.futures import ThreadPoolExecutor
from http.client import HTTPException
from pathlib import Path

ROOT = Path(__file__).resolve().parent
API = "https://www.googleapis.com/drive/v3/files"
UPLOAD = "https://www.googleapis.com/upload/drive/v3/files"


def check(ok, msg):
    if not ok:
        raise RuntimeError(msg)


def dump(data):
    return json.dumps(data, separators=(",", ":"), sort_keys=True).encode()


def read(p):
    return json.loads(p.read_bytes())


def save(p, d):
    tmp = p.with_suffix(".tmp")
    tmp.write_bytes(dump(d))
    os.replace(tmp, p)


def sha(b):
    return hashlib.sha256(b).hexdigest()


def stamp():
    return (
        datetime.datetime.now(datetime.timezone.utc).strftime("%Y%m%d-%H%M%S")
        + "-"
        + uuid.uuid4().hex[:6]
    )


def log(msg):
    print("[Prism Drive Sync]", msg, flush=True)
    with (ROOT / "sync.log").open("a", encoding="utf8") as f:
        f.write(time.ctime() + " " + msg + "\n")


def ident(i):
    check(
        isinstance(i, str) and i and all(x.isalnum() or x in "_-" for x in i),
        "Invalid Drive ID",
    )
    return i


class Drive:
    """Use rclone for OAuth refresh and Drive v3 for immutable packs and session claims."""

    def __init__(self):
        self.guard = threading.Lock()
        self.token = None
        self.refresh(None)

    def refresh(self, old):
        with self.guard:
            if old != self.token:
                return
            cfg = ROOT / "drive.conf"
            result = subprocess.run(
                [
                    ROOT / "rclone.exe",
                    "about",
                    "vault:",
                    "--config",
                    cfg,
                    "--json",
                    "--retries",
                    "2",
                ],
                capture_output=True,
                timeout=90,
            )
            check(
                result.returncode == 0,
                "Cannot reach Drive. Check connection and rclone authorization.",
            )
            c = configparser.RawConfigParser()
            c.read(cfg, encoding="utf8")
            check(c.get("vault", "scope") == "drive.file", "Wrong authorization scope")
            self.token = json.loads(c.get("vault", "token"))["access_token"]

    def call(
        self,
        path,
        method="GET",
        body=None,
        typ="application/json",
        raw=False,
        session=False,
    ):
        for attempt in range(5):
            tok = self.token
            req = http.Request(
                path,
                body,
                {
                    "Authorization": "Bearer " + tok,
                    "Content-Type": typ,
                    "Cache-Control": "no-cache",
                },
                method=method,
            )
            try:
                with http.urlopen(req, timeout=180) as r:
                    if session:
                        uri = r.headers["Location"]
                        check(
                            uri and uri.startswith("https://www.googleapis.com/"),
                            "Invalid Drive upload location",
                        )
                        return uri
                    b = r.read()
                    return b if raw else json.loads(b)
            except errors.HTTPError as e:
                if e.code == 401 and attempt == 0:
                    self.refresh(tok)
                    continue
                if e.code not in (408, 429, 500, 502, 503, 504):
                    raise
            except (OSError, HTTPException):
                pass
            time.sleep(2**attempt)
        raise RuntimeError("Drive request failed after retries")

    def new(self):
        return self.call(API + "/generateIds?count=1&space=drive")["ids"][0]

    def meta(self, i):
        m = self.call(
            API
            + "/"
            + ident(i)
            + "?fields=id,description,trashed,sha256Checksum,parents"
        )
        check(not m.get("trashed"), "Drive file is in Trash")
        return m

    def create(self, i, name, parent=None, desc=None, data=None, folder=False):
        m = {"id": i, "name": name}
        if parent:
            m["parents"] = [parent]
        if desc is not None:
            m["description"] = dump(desc).decode()
        if folder:
            m["mimeType"] = "application/vnd.google-apps.folder"
        try:
            if data is None:
                self.call(API, "POST", dump(m))
            else:
                uri = self.call(
                    UPLOAD + "?uploadType=resumable", "POST", dump(m), session=True
                )
                self.call(uri, "PUT", data, "application/octet-stream")
        except errors.HTTPError as e:
            if e.code != 409:
                raise
        actual = self.meta(i)
        if desc is not None:
            check(
                actual.get("description") == m["description"],
                "World locked by another session. Wait for it to finish uploading.",
            )
        if data is not None:
            check(actual.get("sha256Checksum") == sha(data), "Drive checksum mismatch")

    def head(self, i):
        return json.loads(self.meta(i)["description"])

    def update(self, i, h):
        self.call(
            API + "/" + ident(i), "PATCH", dump({"description": dump(h).decode()})
        )
        check(self.head(i) == h, "Drive update unconfirmed")

    def fetch(self, i):
        return self.call(API + "/" + ident(i) + "?alt=media", raw=True)


def ignored(k):
    return k.lower() == "session.lock" or k.split("/")[-1].lower().startswith(
        "distanthorizons.sqlite"
    )


def _reserved_component(name):
    isreserved = getattr(os.path, "isreserved", None)
    if isreserved is not None:
        return isreserved(name)
    if (
        not name
        or name[-1] in ". "
        or any(ord(char) < 32 or char in '<>:"\\|?*' for char in name)
    ):
        return True
    stem = name.split(".", 1)[0].rstrip(" ").upper()
    return stem in ("CON", "PRN", "AUX", "NUL", "CONIN$", "CONOUT$") or (
        len(stem) == 4 and stem[:3] in ("COM", "LPT") and stem[3] in "123456789¹²³"
    )


def valid(k):
    check(
        k
        and not any(c in k for c in "\\:\x00")
        and all(
            x
            and not _reserved_component(x)
            and x not in (".", "..")
            and x.lower() != ".git"
            for x in k.split("/")
        ),
        "Unsafe world path",
    )


def files(p):
    check(not (p / ".git").exists(), "Git metadata found. Stop and inspect.")

    def fail(e):
        raise e

    for root, ds, fs in os.walk(p, onerror=fail):
        for f in ds + fs:
            a = Path(root) / f
            check(
                not a.is_symlink() and not a.is_junction(),
                "Links not supported inside world",
            )
        for f in fs:
            yield (Path(root) / f).relative_to(p).as_posix()


def scan(p):
    if not p.exists():
        return {}
    check(not p.is_symlink() and not p.is_junction(), "World must be local")
    with gzip.open(p / "level.dat", "rb") as f:
        check(f.read(1) == b"\x0a" and f.read(), "Invalid level.dat")
    result = {}
    for k in sorted(files(p)):
        valid(k)
        if not ignored(k):
            with (p / k).open("rb") as f:
                result[k] = hashlib.file_digest(f, "sha256").hexdigest()
    check(any(k.endswith(".mca") for k in result), "No region files")
    return result


def hashes(man):
    return {k: v[0] for k, v in man.items()}


def publish(d, folder, world, old, current, cache=None, progress=None):
    changed = [k for k, h in current.items() if old.get(k, [None])[0] != h]
    set_changed = set(changed)
    result = {k: old[k] for k in current if k not in set_changed}
    groups = []
    group = []
    size = 0
    for k in changed:
        if size >= 32 * 1024**2:
            groups.append(group)
            group = []
            size = 0
        group.append(k)
        size += (world / k).stat().st_size
    if group:
        groups.append(group)
    log(f"Uploading {len(changed)} changed files in {len(groups)} batches")
    if progress and groups:
        progress(
            f"Uploading changes · 0 of {len(groups)} batches verified", 0, len(groups)
        )

    def batch(keys):
        buf = bytearray()
        index = {}
        for k in keys:
            data = (world / k).read_bytes()
            check(sha(data) == current[k], "World changed during backup")
            packed = zlib.compress(data, 1)
            index[k] = [current[k], None, len(buf), len(packed)]
            buf.extend(packed)
        digest = sha(buf)
        record = cache / digest if cache else None
        if record and record.exists():
            i = read(record)["id"]
            check(
                d.meta(i).get("sha256Checksum") == digest,
                "Saved upload checkpoint invalid",
            )
            for v in index.values():
                v[1] = i
            return index
        i = d.new()
        d.create(i, "data-" + i + ".pack", folder, data=bytes(buf))
        if record:
            save(record, {"id": i})
        for v in index.values():
            v[1] = i
        return index

    with ThreadPoolExecutor(3) as pool:
        for n, index in enumerate(pool.map(batch, groups), 1):
            result.update(index)
            if progress:
                progress(
                    f"Uploading changes · {n} of {len(groups)} batches verified",
                    n,
                    len(groups),
                )
            if n % 10 == 0 or n == len(groups):
                log(f"Verified batch {n}/{len(groups)}")
    if progress:
        progress("Verifying the uploaded snapshot…")
    check(
        hashes(result) == current and current == scan(world),
        "World changed during upload. Stopping.",
    )
    i = d.new()
    data = dump(result)
    d.create(i, "snapshot-" + stamp() + ".json", folder, data=data)
    return {"id": i, "sha": sha(data)}


def manifest(d, h):
    raw = d.fetch(h["snapshot"]["id"])
    check(sha(raw) == h["snapshot"]["sha"], "Invalid snapshot")
    m = json.loads(raw)
    check(
        "level.dat" in m and len(set(k.casefold() for k in m)) == len(m),
        "Invalid snapshot paths",
    )
    for k in m:
        valid(k)
        check(not ignored(k), "Unexpected cache in snapshot")
    return m


def stage(d, m, world, local, target):
    target.mkdir(parents=True)
    groups = {}
    for k, (digest, i, offset, n) in m.items():
        dst = target / k
        dst.parent.mkdir(parents=True, exist_ok=True)
        if local.get(k) == digest:
            shutil.copy2(world / k, dst)
        else:
            groups.setdefault(i, []).append((dst, digest, offset, n))

    def fetch(i):
        b = d.fetch(i)
        for dst, digest, offset, n in groups[i]:
            raw = zlib.decompress(b[offset : offset + n])
            check(sha(raw) == digest, "Downloaded data failed verification")
            dst.write_bytes(raw)

    with ThreadPoolExecutor(3) as pool:
        for n, _ in enumerate(pool.map(fetch, groups), 1):
            if n % 10 == 0 or n == len(groups):
                log(f"Downloaded batch {n}/{len(groups)}")
    check(scan(target) == hashes(m), "Staged world mismatch")


def swap_directory(world, home):
    """Keep both renames on the save volume, outside the singleplayer menu."""
    if (
        world.drive.casefold() == home.drive.casefold()
        and world.parent.stat().st_dev == home.stat().st_dev
    ):
        return home
    staging = world.parent.parent / ".prism-drive-sync"
    check(not staging.is_symlink() and not staging.is_junction(), "Unsafe staging path")
    staging.mkdir(exist_ok=True)
    check(
        staging.stat().st_dev == world.parent.stat().st_dev,
        "Staging must be on the saves volume",
    )
    return staging


def check_world_closed(world):
    # Minecraft holds a byte-range lock while a world is open. Test that
    # specific save instead of blocking every Java process on the computer.
    lock = world / "session.lock"
    if os.name != "nt" or not lock.exists():
        return
    import msvcrt

    try:
        with lock.open("rb") as stream:
            msvcrt.locking(stream.fileno(), msvcrt.LK_NBLCK, 1)
            msvcrt.locking(stream.fileno(), msvcrt.LK_UNLCK, 1)
    except OSError as exc:
        raise RuntimeError(
            "Close Minecraft. The selected save is locked or unavailable."
        ) from exc


class Vault:
    """One local copy, one shared head and one unique claim ID per generation."""

    def __init__(self, d, home, world):
        self.d = d
        self.home = home
        self.world = world
        self.link = home / "vault.json"
        self.base = home / "baseline.json"
        self.lock = home / "session.json"

    def seed(self):
        check(not self.link.exists(), "Already linked")
        original = self.home / "original"
        cur = scan(self.world)
        check(cur, "Missing local save")
        if not original.exists() or scan(original) != cur:
            original = self.home / ("initial-" + sha(dump(cur))[:16])
            if not original.exists():
                for k in cur:
                    (original / k).parent.mkdir(parents=True, exist_ok=True)
                    shutil.copy2(self.world / k, original / k)
            check(scan(original) == cur, "Initial backup verification failed")
        f = self.home / "initializing.json"
        if not f.exists():
            save(f, dict(folder=self.d.new(), head=self.d.new()))
        link = read(f)
        self.d.create(link["folder"], "Prism Drive Sync - world snapshots", folder=True)
        snap = self.home / "initial-snapshot.json"
        cache = self.home / "checkpoints"
        cache.mkdir(exist_ok=True)
        if not snap.exists():
            save(snap, publish(self.d, link["folder"], original, {}, cur, cache))
        state = self.home / "initial-head.json"
        if not state.exists():
            save(state, dict(snapshot=read(snap), next=self.d.new()))
        self.d.create(
            link["head"], "CURRENT - do not edit", link["folder"], read(state)
        )
        check(
            hashes(manifest(self.d, self.d.head(link["head"]))) == cur,
            "Initial cloud snapshot mismatch",
        )
        check(
            scan(self.world) == cur,
            "Local world changed during setup. Keep Prism closed.",
        )
        save(self.base, cur)
        save(self.link, link)
        log("Initial snapshot verified")

    def pre(self):
        check(
            not self.lock.exists(),
            "Unfinished session on this computer. Close Minecraft and use Recover.cmd.",
        )
        link = read(self.link)
        h = self.d.head(link["head"])
        local = scan(self.world)
        check(
            local == (read(self.base) if self.base.exists() else {}),
            "Local world differs from last verified version. Refusing to overwrite local progress.",
        )
        # Every contender must create the same pre-generated Drive file ID.
        # Only its owner can advance the head to a new claim ID.
        owner = {"key": uuid.uuid4().hex, "time": stamp()}
        s = dict(head=h, owner=owner, phase="claim")
        save(self.lock, s)
        try:
            self.d.create(h["next"], "session-" + owner["time"], link["folder"], owner)
        except RuntimeError as e:
            if str(e).startswith("World locked"):
                self.lock.unlink()
            raise
        check(self.d.head(link["head"]) == h, "Cloud changed during lock acquisition")
        m = manifest(self.d, h)
        if local != hashes(m):
            # Never patch the live save in place. Verify a sibling tree first.
            storage = swap_directory(self.world, self.home)
            target = storage / ("staging-" + stamp())
            old = storage / ("previous-" + stamp())
            s.update(target=str(target), old=str(old), phase="download")
            save(self.lock, s)
            stage(self.d, m, self.world, local, target)
            check(scan(self.world) == local, "Local files changed while downloading")
            if local:
                for k in files(self.world):
                    if ignored(k) and k.lower() != "session.lock":
                        dst = target / k
                        dst.parent.mkdir(exist_ok=True, parents=True)
                        try:
                            os.link(self.world / k, dst)
                        except OSError:
                            shutil.copy2(self.world / k, dst)
            s["phase"] = "swap"
            save(self.lock, s)
            if local:
                self.world.rename(old)
            try:
                target.rename(self.world)
            except BaseException:
                if local:
                    old.rename(self.world)
                raise
            save(self.base, hashes(m))
            if local:
                # Only retire the previous generated rollback after its replacement is complete.
                previous = self.home / "previous.json"
                if previous.exists():
                    path = Path(read(previous)["path"])
                    if (
                        path.parent == storage
                        and path.name.startswith("previous-")
                        and path != old
                        and path.is_dir()
                        and not path.is_junction()
                        and not path.is_symlink()
                    ):
                        shutil.rmtree(path)
                save(previous, {"path": str(old)})
        s["phase"] = "play"
        save(self.lock, s)
        log("Session locked. Local save ready.")

    def finish(self, recover=False, progress=None):
        check(self.lock.exists(), "No session to finish")
        link = read(self.link)
        s = read(self.lock)
        h = s["head"]
        latest = self.d.head(link["head"])
        if latest != h:
            check(recover, "Unexpected cloud update")
            if s.get("new") == latest:
                save(self.base, hashes(manifest(self.d, latest)))
            else:
                check(
                    scan(self.world) == (read(self.base) if self.base.exists() else {}),
                    "Cloud advanced and local changes exist. Preserve both and inspect.",
                )
            self.lock.unlink()
            return
        if recover and s["phase"] == "claim":
            try:
                self.d.create(
                    h["next"],
                    "session-" + s["owner"]["time"],
                    link["folder"],
                    s["owner"],
                )
            except RuntimeError as e:
                if str(e).startswith("World locked"):
                    self.lock.unlink()
                raise
        check(self.d.head(h["next"]) == s["owner"], "Another device owns this session")
        if progress:
            progress("Checking the local save for changes…")
        cur = scan(self.world)
        snapshot = h["snapshot"]
        if s["phase"] == "play":
            old = manifest(self.d, h)
            check(
                cur and read(self.base) == hashes(old),
                "Unknown baseline. Keeping lock.",
            )
            if cur != hashes(old):
                snapshot = publish(
                    self.d, link["folder"], self.world, old, cur, progress=progress
                )
        else:
            check(recover, "Interrupted download. Use Recover.cmd.")
            if s["phase"] == "swap":
                if not cur and Path(s["old"]).exists():
                    Path(s["old"]).rename(self.world)
                    cur = scan(self.world)
                if cur == hashes(manifest(self.d, h)):
                    save(self.base, cur)
            check(
                cur == (read(self.base) if self.base.exists() else {}),
                "Inspect local files before recovery.",
            )
        if progress:
            progress("Confirming the Drive snapshot and releasing the session…")
        s["new"] = dict(snapshot=snapshot, next=self.d.new())
        save(self.lock, s)
        check(self.d.head(link["head"]) == h, "Cloud advanced unexpectedly")
        self.d.update(link["head"], s["new"])
        if cur:
            save(self.base, cur)
        self.lock.unlink()
        log("Drive verified. Safe to switch devices.")


def show_sync_progress():
    import queue
    import tkinter as tk
    from tkinter import ttk

    messages = queue.SimpleQueue()

    def read_updates():
        for line in sys.stdin:
            messages.put(json.loads(line))
        messages.put(
            (
                "Sync ended before verification. Check sync.log before switching devices.",
                None,
                None,
                "error",
            )
        )

    window = tk.Tk()
    window.title("Prism Drive Sync")
    window.resizable(False, False)
    panel = ttk.Frame(window, padding=20)
    panel.grid()
    status = ttk.Label(panel, text="Connecting to Google Drive…", wraplength=390)
    status.grid(sticky="w")
    bar = ttk.Progressbar(panel, mode="indeterminate", length=400)
    bar.grid(sticky="ew", pady=(14, 14))
    bar.start(15)
    dismiss = ttk.Button(panel, text="Hide", command=window.destroy)
    dismiss.grid(sticky="e")
    window.lift()
    window.attributes("-topmost", True)
    window.after(1000, lambda: window.attributes("-topmost", False))
    window.update_idletasks()
    x = max(0, (window.winfo_screenwidth() - window.winfo_reqwidth()) // 2)
    y = max(0, (window.winfo_screenheight() - window.winfo_reqheight()) // 2)
    window.geometry(f"+{x}+{y}")

    def refresh():
        while not messages.empty():
            message, completed, total, result = messages.get_nowait()
            status.configure(text=message)
            if result:
                window.title(
                    "Prism Drive Sync complete"
                    if result == "success"
                    else "Prism Drive Sync stopped"
                )
                bar.stop()
                bar.configure(
                    mode="determinate", maximum=1, value=int(result == "success")
                )
                dismiss.configure(text="OK")
                return
            if total is not None:
                bar.stop()
                bar.configure(mode="determinate", maximum=total, value=completed)
            elif bar.cget("mode") != "indeterminate":
                bar.configure(mode="indeterminate")
                bar.start(15)
        window.after(75, refresh)

    threading.Thread(target=read_updates, daemon=True).start()
    window.after(75, refresh)
    window.mainloop()


def finish_post(world):
    popup = None
    windowed = Path(sys.executable).with_name("pythonw.exe")
    if not windowed.is_file():
        windowed = Path(sys.executable)
    try:
        popup = subprocess.Popen(
            [
                windowed,
                "-I",
                __file__,
                "progress-window",
            ],
            stdin=subprocess.PIPE,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            text=True,
            creationflags=subprocess.DETACHED_PROCESS
            | subprocess.CREATE_NEW_PROCESS_GROUP,
        )
    except OSError as error:
        log(f"Could not open the sync progress window: {error}")

    def update(message, completed=None, total=None, result=None):
        if popup:
            try:
                popup.stdin.write(
                    json.dumps((message, completed, total, result)) + "\n"
                )
                popup.stdin.flush()
            except OSError:
                # The player can hide the window while the sync continues.
                pass

    try:
        Vault(Drive(), ROOT, world).finish(progress=update)
        update("Google Drive verified. Safe to switch devices.", result="success")
    except Exception:
        update("Sync stopped. Check sync.log before switching devices.", result="error")
        raise
    finally:
        if popup:
            try:
                popup.stdin.close()
            except OSError:
                pass


def main():
    import msvcrt

    op = sys.argv[1]
    if op == "progress-window":
        show_sync_progress()
        return
    guard = (ROOT / "running.lock").open("a+b")
    guard.seek(0)
    msvcrt.locking(guard.fileno(), msvcrt.LK_NBLCK, 1)
    world = Path(read(ROOT / "device.json")["world"])
    if op in ("pre", "post") and os.environ.get("INST_MC_DIR"):
        check(
            Path(os.environ["INST_MC_DIR"]).resolve() == world.parent.parent.resolve(),
            "Wrong Prism instance",
        )
    check_world_closed(world)
    log("Starting " + op)
    if op == "post":
        finish_post(world)
        return
    v = Vault(Drive(), ROOT, world)
    if op == "seed":
        v.seed()
    elif op == "pre":
        v.pre()
    elif op == "recover":
        v.finish(True)
    elif op == "test":
        v.pre()
        v.finish()
    elif op == "verify":
        h = v.d.head(read(v.link)["head"])
        m = manifest(v.d, h)
        p = ROOT / ("restore-test-" + stamp())
        stage(v.d, m, v.world, {}, p)
        check(scan(p) == read(v.base), "Restored files differ")
        log("Full download test verified")
        shutil.rmtree(p)
    else:
        raise RuntimeError("Unknown operation")


if __name__ == "__main__":
    try:
        main()
    except Exception as e:
        log("STOPPED " + str(e) + ". Do not switch devices. See sync.log.")
        sys.exit(1)
