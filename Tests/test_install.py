import json
from pathlib import Path
import runpy
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch
import uuid

installer = runpy.run_path(str(Path(__file__).resolve().parents[1] / "scripts/install.py"))


class InstallerTests(unittest.TestCase):
    def setUp(self):
        temp = TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.state = self.root / ".mk3live-install"
        self.state.mkdir()

    def test_pruning_preserves_pending_transactions_and_unknown_content(self):
        current, old, foreign, link = [self.state / uuid.uuid4().hex for _ in range(4)]
        for directory in (current, old, foreign):
            directory.mkdir()
        (foreign / "script").mkdir()
        link.symlink_to(old)
        journal = self.state / "transaction.json"
        journal.write_text("{}")
        installer["prune_backups"](self.state, current)
        self.assertTrue(old.exists())
        journal.unlink()
        installer["prune_backups"](self.state, current)
        self.assertFalse(old.exists())
        self.assertTrue(current.exists() and foreign.exists() and link.is_symlink())

    def test_remove_then_rollback_keeps_one_reversible_snapshot(self):
        script = self.root / "Remote Scripts/MK3Live/__init__.py"
        script.parent.mkdir(parents=True)
        script.write_text("from .surface import HardwareBench")
        with patch("builtins.print"):
            for action, present in [("remove", False), ("rollback", True), ("rollback", False)]:
                installer["manage"](action, None, self.root, self.root)
                self.assertEqual(script.exists(), present)
                record = json.loads((self.state / "previous.json").read_text())
                self.assertEqual([p.name for p in self.state.iterdir() if p.is_dir()], [record["backup"]])
