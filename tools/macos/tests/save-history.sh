#!/bin/sh
# Exercise the exact embedded source, using only private synthetic fixtures.
set -eu
export PYTHONDONTWRITEBYTECODE=1
cd "$(dirname "$0")/../../.."
fixture=$(mktemp -d "${TMPDIR:-/tmp}/macbox-history.XXXXXX")
trap 'rm -f "$fixture/save_history.py" "$fixture/check.py"; rmdir "$fixture"' EXIT
sed '1,/^exec \/usr\/bin\/python3/d; /^PYTHON$/,$d' tools/macos/save-history.sh > "$fixture/save_history.py"
cat > "$fixture/check.py" <<'PYTHON'
#!/usr/bin/env python3
"""Synthetic fixtures only. Does not require a game, Wine or a controller."""
from pathlib import Path
import struct
import subprocess
import sys
import tempfile
import time
import unittest
from unittest.mock import patch

import save_history as sh


class TestHistory(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name) / "data"
        self.hist = Path(tmp.name) / "history"
        self.hist.mkdir()
        self.box = Path("saves/user/service/Slot~0123456789abcdef")
        self.v = self.root / self.box / "v1"
        self.v.mkdir(parents=True)
        self.manifest = b"".join(struct.pack("<I", len(s)) + s for s in (b"Slot", b"", b"A"))
        (self.v / "manifest").write_bytes(self.manifest)
        (self.v / "0").write_bytes(b"first")
        (self.root / "storage").mkdir()
        (self.root / "storage/settings").write_bytes(b"settings")

    def snapshot(self):
        return sh.backup(self.root, self.hist)

    def test_partial_ignored_and_duplicate_avoided(self):
        a = self.snapshot()
        for name in ("v2.new", "v2", "v03", "v4"):
            other = self.v.parent / name
            other.mkdir()
            (other / "manifest").write_bytes(self.manifest if name != "v4" else b"bad")
            if name != "v2":
                (other / "0").write_bytes(b"invalid")
        self.assertEqual(self.snapshot(), a)
        (self.v.parent / "v2/0").write_bytes(b"second")
        b = self.snapshot()
        self.assertNotEqual(a, b)
        self.assertFalse((b / self.box / "v1").exists())
        self.assertEqual((b / self.box / "v2/0").read_bytes(), b"second")
        self.assertEqual(len(sh.snapshots(self.hist)), 2)

    def test_status_distinguishes_commit_time_from_backup_and_detects_changes(self):
        sh.os.utime(self.v / "manifest", (1234567890, 1234567890))
        self.snapshot()
        cmd = [sys.executable, sh.__file__, "--title", str(self.root),
               "--history", str(self.hist), "status"]
        output = subprocess.check_output(cmd, text=True)
        self.assertIn(sh.datetime.fromtimestamp(1234567890).isoformat(), output)
        (self.v / "0").write_bytes(b"new")
        self.assertNotEqual(subprocess.run(cmd, capture_output=True).returncode, 0)

    def test_racing_commit_not_published(self):
        real_copy = sh.shutil.copy2
        def copy(*args, **kwargs):
            result = real_copy(*args, **kwargs)
            (self.v / "0").write_bytes(b"changed")
            return result
        with patch.object(sh.shutil, "copy2", copy):
            with self.assertRaises(ValueError):
                self.snapshot()
        self.assertEqual(sh.snapshots(self.hist), [])

    def test_symlink_and_extra_blob_rejected(self):
        a = self.snapshot()
        (a / "saves/extra").write_bytes(b"extra")
        with self.assertRaises(ValueError):
            sh.verify(a)
        (self.root / "storage/link").symlink_to(self.v)
        with self.assertRaises(ValueError):
            self.snapshot()

    def test_corrupt_backup_preserved(self):
        a = self.snapshot()
        (a / self.box / "v1/0").write_bytes(b"corrupt")
        with self.assertRaises(ValueError):
            sh.verify(a)
        self.assertNotEqual(self.snapshot(), a)
        self.assertTrue(a.exists())

    @unittest.skipUnless(sys.platform == "darwin", "Darwin directory exchange")
    @patch.object(sh, "game_closed")
    def test_restore_keeps_rollback_and_settings(self, stopped):
        a = self.snapshot()
        (self.v / "0").write_bytes(b"current")
        (self.root / "storage/settings").write_bytes(b"current")
        sh.restore(self.root, a)
        self.assertEqual(stopped.call_count, 2)
        rollback, = self.root.glob(".restore-*")
        self.assertEqual((rollback / self.box / "v1/0").read_bytes(), b"current")
        self.assertEqual((self.v / "0").read_bytes(), b"first")
        self.assertEqual((self.root / "storage/settings").read_bytes(), b"current")
        self.assertEqual(len(sh.verify(a)), 3)

    @unittest.skipUnless(hasattr(sh.select, "kqueue"), "kqueue process notifications")
    def test_follow_and_exit(self):
        child = subprocess.Popen([sys.executable, "-c", "import sys; sys.stdin.read()"],
                                 stdin=subprocess.PIPE)
        try:
            cmd = [sys.executable, sh.__file__, "--title", str(self.root),
                   "--history", str(self.hist)]
            subprocess.run(cmd + ["follow", str(child.pid)], check=True)
            self.assertNotEqual(subprocess.run(cmd + ["backup"], stderr=subprocess.PIPE).returncode, 0)
            (self.v / "0").write_bytes(b"during")
            self.wait_snapshot(2)
            (self.v / "0").write_bytes(b"on exit")
        finally:
            child.communicate()
        self.wait_snapshot(3)
        latest = sh.snapshots(self.hist)[0]
        self.assertEqual((latest / self.box / "v1/0").read_bytes(), b"on exit")

    def wait_snapshot(self, count):
        for _ in range(80):
            if len(sh.snapshots(self.hist)) == count:
                return
            time.sleep(0.1)
        self.fail((self.hist / "watch.log").read_text())


if __name__ == "__main__":
    unittest.main()
PYTHON
/usr/bin/python3 -B "$fixture/check.py"
