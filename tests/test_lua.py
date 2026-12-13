"""Run production Lua against deterministic host doubles in a private runtime."""
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]


@unittest.skipUnless(shutil.which("nvim"), "Lua simulations require Neovim with -l")
class Lua(unittest.TestCase):
    def simulate(self, name):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "simulation-only").touch()
            shutil.copytree(ROOT / "lua", root / "lua")
            (root / "runtime").mkdir()
            (root / "tests").mkdir()
            shutil.copyfile(ROOT / "tests/host_live.lua", root / "tests/host_live.lua")
            result = subprocess.run(
                ["nvim", "--headless", "-u", "NONE", "-i", "NONE", "-n", "-l",
                 ROOT / "tests" / name], cwd=root, capture_output=True, timeout=15)
            self.assertEqual(result.returncode, 0,
                             (result.stdout + result.stderr).decode(errors="replace"))

    def test_music(self):
        self.simulate("music_offline.lua")

    def test_safety(self):
        self.simulate("safety_offline.lua")
