import os
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent


class ContextSetupTests(unittest.TestCase):
    def test_reinitialization_preserves_private_context_and_credentials(self):
        with tempfile.TemporaryDirectory() as directory:
            mission = Path(directory)
            env = dict(os.environ, MISSION=directory)
            subprocess.run([str(ROOT / "scripts/init-context.sh")], env=env, check=True, capture_output=True)
            self.assertTrue((mission / "AGENTS.md").is_file())
            self.assertEqual((mission / "vigia.env").stat().st_mode & 0o777, 0o600)
            for filename in ["memory.md", "AGENTS.md", "vigia.env"]:
                (mission / filename).write_text("private local content")
            subprocess.run([str(ROOT / "scripts/init-context.sh")], env=env, check=True, capture_output=True)
            for filename in ["memory.md", "AGENTS.md", "vigia.env"]:
                self.assertEqual((mission / filename).read_text(), "private local content")
