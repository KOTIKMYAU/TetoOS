"""Offline regression tests for the Settings updater."""
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "payload/.config/quickshell/scripts"))
import teto_update as updater


class UpdateTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        home = Path(tmp.name)
        repo = home / "repo"
        state = home / ".local/state/tetoos"
        state.mkdir(parents=True)
        self.marker = state / "revision"
        patches = patch.multiple(updater, HOME=home, STATE=state, CACHE=repo)
        patches.start()
        self.addCleanup(patches.stop)
        updater.git("init", "-q", str(repo))
        self.working = home / ".config/quickshell"
        self.working.mkdir(parents=True)
        self.source = repo / "payload/.config/quickshell"
        self.source.mkdir(parents=True)
        for folder in (self.working, self.source):
            (folder / "test.qml").write_text("old")
        self.base = self.commit()
        self.marker.write_text(self.base)
        (self.source / "test.qml").write_text("new")
        (self.source / "add.qml").write_text("added")
        (self.source / "desktop-widgets.ini").write_text("defaults")
        self.target = self.commit()
        fetch = patch.object(updater, "fetch", return_value=self.target)
        fetch.start()
        self.addCleanup(fetch.stop)

    def commit(self):
        updater.git("add", ".", cwd=updater.CACHE)
        updater.git("-c", "user.name=Test", "-c", "user.email=test@localhost",
                    "commit", "-qm", "test", cwd=updater.CACHE)
        return updater.git("rev-parse", "HEAD", cwd=updater.CACHE).decode().strip()

    def test_preview_install_and_recheck(self):
        info = updater.update("revision")
        self.assertEqual(len(info["files"]), 2)
        self.assertEqual((self.working / "test.qml").read_text(), "old")
        result = updater.update("revision", info["target"])
        self.assertEqual((self.working / "test.qml").read_text(), "new")
        self.assertFalse((self.working / "desktop-widgets.ini").exists())
        backup = Path(result["backup"]) / "files"
        self.assertEqual((backup / ".config/quickshell/test.qml").read_text(), "old")
        self.assertEqual((backup / ".local/state/tetoos/revision").read_text(), self.base)
        self.assertNotIn("target", updater.update("revision"))

    def test_stale_preview_and_local_changes(self):
        with self.assertRaises(updater.UpdateError):
            updater.update("revision", "0"*40)
        (self.working / "test.qml").write_text("personal")
        with self.assertRaises(updater.UpdateError):
            updater.update("revision", self.target)
        self.assertFalse((self.working / "add.qml").exists())

    def test_rollback(self):
        replace = updater.replace
        def fail_marker(rel, data, mode):
            if rel.name == "revision":
                raise OSError("test failure")
            replace(rel, data, mode)
        with patch.object(updater, "replace", fail_marker), self.assertRaises(OSError):
            updater.update("revision", self.target)
        self.assertEqual(self.marker.read_text(), self.base)
        self.assertFalse((self.working / "add.qml").exists())
        self.assertEqual((self.working / "test.qml").read_text(), "old")


if __name__ == "__main__":
    unittest.main()
