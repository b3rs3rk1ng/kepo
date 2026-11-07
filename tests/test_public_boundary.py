import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent


class PublicBoundaryTests(unittest.TestCase):
    def test_staged_private_data_cannot_be_hidden_by_editing_working_tree(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "scripts").mkdir()
            checker = root / "scripts/check-public.py"
            checker.write_text((ROOT / "scripts/check-public.py").read_text())
            subprocess.run(["git", "init", "-q", str(root)], check=True)
            sample = root / "sample.py"
            sample.write_text("contact = " + repr("member" + "@" + "private.invalid"))
            subprocess.run(["git", "-C", str(root), "add", "sample.py"], check=True)
            sample.write_text("# clean working tree content")
            result = subprocess.run(["python3", str(checker)], capture_output=True, text=True)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("non-example email", result.stdout)
            sample.write_text("contact = " + repr("member" + "@" + "example.test"))
            subprocess.run(["git", "-C", str(root), "add", "sample.py"], check=True)
            result = subprocess.run(["python3", str(checker)], capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
