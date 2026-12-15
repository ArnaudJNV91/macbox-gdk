#!/bin/sh
# Keep history outside the install and the title directory. Requires macOS and Python 3.9+.
set -eu
exec /usr/bin/python3 -B - "$@" <<'PYTHON'
"""Local snapshots of committed XGameSave versions. No network or game hooks."""
import argparse
import ctypes
from contextlib import closing
from datetime import datetime
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import select
import shutil
import signal
import stat
import subprocess
import sys
import tempfile
import time

ID = re.compile(r"[0-9]{8}-[0-9]{6}-[0-9]{6}")
VERSION = re.compile(r"v[1-9][0-9]{0,19}")
ERRORS = (OSError, ValueError)


def check(condition, message):
    if not condition:
        raise ValueError(message)


def entries(path):
    check(stat.S_ISDIR(path.lstat().st_mode), "Expected directory, no symlinks")
    return sorted(path.iterdir())


def file_stamp(path):
    s = path.lstat()
    check(stat.S_ISREG(s.st_mode), "Expected regular file, no symlinks")
    return s.st_ino, s.st_size, s.st_mtime_ns, s.st_ctime_ns


def manifest_files(version):
    # xgamesave.rs serializes name, display name, then one string per blob.
    manifest = version / "manifest"
    check(file_stamp(manifest)[1] <= 16 << 20, "Oversized manifest")
    data = manifest.read_bytes()
    offset = count = 0
    while offset < len(data):
        check(offset + 4 <= len(data), "Truncated manifest")
        size = int.from_bytes(data[offset:offset+4], "little")
        offset += 4
        check(offset + size <= len(data), "Truncated manifest string")
        data[offset:offset+size].decode("utf-8")
        offset += size
        count += 1
    check(count >= 2, "Missing container name")
    return [manifest] + [version / str(i) for i in range(count - 2)]


def inventory(root):
    """Match the runtime's newest complete version without pruning old saves."""
    paths = {}
    for user in entries(root / "saves"):
        if user.name.startswith("."):
            continue
        for service in entries(user):
            if service.name.startswith("."):
                continue
            for container in entries(service):
                if not re.search(r"~[0-9a-f]{16}$", container.name):
                    continue
                versions = [v for v in entries(container) if VERSION.fullmatch(v.name)
                            and int(v.name[1:]) < 2**64]
                for version in sorted(versions, key=lambda v: int(v.name[1:]), reverse=True):
                    check(not version.is_symlink(), "Unexpected version symlink")
                    try:
                        files = {str(f.relative_to(root)): file_stamp(f)
                                 for f in manifest_files(version)}
                    except (FileNotFoundError, NotADirectoryError, ValueError):
                        continue
                    paths.update(files)
                    break
                else:
                    check(not versions, "No readable version in a save container")
    check(paths, "No committed save yet")
    storage = root / "storage"
    if storage.exists():
        def visit(directory):
            for file in entries(directory):
                if stat.S_ISDIR(file.lstat().st_mode):
                    visit(file)
                else:
                    paths[str(file.relative_to(root))] = file_stamp(file)
        visit(storage)
    return paths


def digest(path):
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def hashes(root, files):
    return {f: digest(root / f) for f in files}


def verify(root):
    check(not root.is_symlink(), "Unexpected snapshot symlink")
    idx = root / "index.json"
    file_stamp(idx)
    expected = json.loads(idx.read_text())
    actual = hashes(root, inventory(root))
    check(actual == expected, "Snapshot checksum mismatch")
    # Reject extra versions, symlinks and unlisted payloads on restore.
    for directory, dirs, files in os.walk(root):
        for name in dirs + files:
            p = Path(directory) / name
            check(not p.is_symlink(), "Unexpected symlink")
            if name in files and p != idx:
                check(str(p.relative_to(root)) in actual, "Unlisted file")
    return actual


def snapshots(history):
    return [d for d in reversed(entries(history)) if ID.fullmatch(d.name)]


def backup(root, history):
    before = inventory(root)
    expected = hashes(root, before)
    current = snapshots(history)
    if current:
        try:
            if verify(current[0]) == expected and inventory(root) == before:
                return current[0]
        except ERRORS:
            print("Previous snapshot unreadable, preserving it.", file=sys.stderr)
    name = datetime.now().strftime("%Y%m%d-%H%M%S-%f")
    with tempfile.TemporaryDirectory(dir=history, prefix=".copy-") as tmp:
        stage = Path(tmp) / "snapshot"
        for rel in before:
            dst = stage / rel
            dst.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
            shutil.copy2(root / rel, dst, follow_symlinks=False)
        (stage / "index.json").write_text(json.dumps(expected, sort_keys=True))
        verify(stage)
        check(inventory(root) == before, "Save changed during snapshot")
        stage.rename(history / name)
    print("Saved", name, flush=True)
    return history / name


def game_closed():
    result = subprocess.run(["/usr/bin/pgrep", "-f", r"[/\\]gdk-run[.]exe"], stdout=subprocess.DEVNULL)
    check(result.returncode == 1, "Close the game before restoring")


def restore(root, snapshot):
    """Only restore saves. Keep settings, caches and any old saves intact."""
    game_closed()
    expected = {p: v for p, v in verify(snapshot).items() if p.startswith("saves/")}
    root.mkdir(exist_ok=True, parents=True)
    dest = root / "saves"
    check(not dest.is_symlink(), "Unexpected saves symlink")
    stage = Path(tempfile.mkdtemp(dir=root, prefix=".restore-"))
    shutil.copytree(snapshot / "saves", stage / "saves", symlinks=True)
    check(hashes(stage, inventory(stage)) == expected, "Invalid restored copy")
    game_closed()
    if dest.exists():
        check(dest.is_dir(), "Invalid destination")
        # Darwin RENAME_SWAP exchanges directories in a single filesystem operation.
        swap = ctypes.CDLL(None, use_errno=True).renamex_np
        swap.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_uint]
        if swap(os.fsencode(stage / "saves"), os.fsencode(dest), 2):
            raise OSError(ctypes.get_errno(), "Atomic save exchange failed")
        print("Previous save tree preserved in", stage)
    else:
        (stage / "saves").rename(dest)
        stage.rmdir()
    print("Restored", snapshot.name)


def watch(root, history, pid, last, ready):
    # kqueue watches exit across exec, without taking input or polling ps.
    with closing(select.kqueue()) as queue:
        event = select.kevent(pid, filter=select.KQ_FILTER_PROC,
                              flags=select.KQ_EV_ADD | select.KQ_EV_ONESHOT,
                              fflags=select.KQ_NOTE_EXIT)
        try:
            queue.control([event], 0, 0)
        except ProcessLookupError:
            if last:
                backup(root, history)
            return
        os.write(ready, b"1")
        os.close(ready)
        warning = None
        while not queue.control(None, 1, 2):
            try:
                now = inventory(root)
                if now != last:
                    backup(root, history)
                    last = now
                warning = None
            except ERRORS as error:
                if str(error) != warning:
                    warning = str(error)
                    print("Retrying snapshot:", error, file=sys.stderr)
        backup(root, history)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--title", type=Path, required=True, help="directory containing saves/")
    parser.add_argument("--history", type=Path, required=True, help="dedicated to this title and profile")
    parser.add_argument("action", choices=["backup", "list", "verify", "restore", "follow", "status"],
                        nargs="?", default="status")
    parser.add_argument("value", nargs="?")
    args = parser.parse_args()
    root, history = args.title.resolve(), args.history.resolve()
    check(root != history and root not in history.parents and history not in root.parents,
          "History must be separate from title data")
    os.umask(0o077)
    history.mkdir(parents=True, mode=0o700, exist_ok=True)
    if args.action == "list":
        for snap in snapshots(history):
            print(snap.name)
        return
    if args.action in ("status", "verify"):
        if args.value:
            check(ID.fullmatch(args.value), "Invalid ID")
            latest = history / args.value
        else:
            saved = snapshots(history)
            check(saved, "No snapshot")
            latest = saved[0]
        verified = verify(latest)
        print("Verified", latest.name, len(verified), "files")
        if args.action == "status":
            current = inventory(root)
            check(verified == hashes(root, current) and inventory(root) == current,
                  "Current saves differ. Wait for the next snapshot or run backup")
            print("Current saves match")
            for key in sorted(verified):
                if key.startswith("saves/") and key.endswith("/manifest"):
                    stamp = datetime.fromtimestamp((latest / key).stat().st_mtime)
                    print(stamp.isoformat(timespec="seconds"), Path(key).parent.parent.name,
                          Path(key).parent.name)
        return
    with (history / ".lock").open("a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise ValueError("A session or backup is still running")
        if args.action == "restore":
            check(args.value and ID.fullmatch(args.value), "Supply an exact snapshot ID")
            restore(root, history / args.value)
        elif args.action == "backup":
            backup(root, history)
        else:
            check(args.value and args.value.isdecimal() and int(args.value) > 1, "Supply a PID")
            pid = int(args.value)
            try:
                previous = inventory(root)
            except (FileNotFoundError, ValueError) as err:
                if (root / "saves").exists() and str(err) != "No committed save yet":
                    raise
                check(not snapshots(history),
                      "Missing saves. Check history before starting a new game")
                previous = {}
            if previous:
                backup(root, history)
            # Finish the preflight synchronously. The child owns the same lock
            # until the supervised PID exits, including abnormal terminations.
            read_end, ready = os.pipe()
            if os.fork():
                os.close(ready)
                check(os.read(read_end, 1) == b"1", "Cannot track session. Check watch.log")
                os.close(read_end)
                return
            os.close(read_end)
            os.setsid()
            with open(os.devnull, "rb") as null, (history / "watch.log").open("ab") as log:
                os.dup2(null.fileno(), 0)
                os.dup2(log.fileno(), 1)
                os.dup2(log.fileno(), 2)
            signal.signal(signal.SIGHUP, signal.SIG_IGN)
            watch(root, history, pid, previous, ready)


if __name__ == "__main__":
    try:
        main()
    except ERRORS as error:
        sys.exit(f"save history: {error}")
PYTHON
