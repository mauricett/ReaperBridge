"""Run the actual module in a private copy, never against a live bridge."""
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import time
import unittest


class CLI(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        package = Path(__file__).resolve().parents[1] / "reaper_bridge"
        shutil.copytree(package, self.root / package.name, ignore=shutil.ignore_patterns("__pycache__"))
        self.runtime = self.root / "runtime"
        self.runtime.mkdir()
        self.session = "a"*32
        self.project = "b"*32

    def cli(self, *args, reply=None, code=0):
        with subprocess.Popen([sys.executable, "-E", "-m", "reaper_bridge", *args],
                              cwd=self.root, stdout=subprocess.PIPE, stderr=subprocess.PIPE) as proc:
            try:
                if reply is not None:
                    inbox = self.runtime / f"{self.session}.req"
                    deadline = time.monotonic() + 5
                    while not inbox.exists():
                        if proc.poll() is not None or time.monotonic() > deadline:
                            self.fail("CLI did not publish a request")
                        time.sleep(0.01)
                    rid, self.version, expires, self.body = inbox.read_text().split(" ", 3)
                    self.assertGreater(int(expires), time.time())
                    inbox.unlink()
                    tmp = self.runtime / "reply.tmp"
                    tmp.write_text(json.dumps(dict(id=rid, session=self.session, **reply)))
                    tmp.rename(self.runtime / f"{self.session}.{rid}.json")
                out, err = proc.communicate(timeout=6)
            finally:
                if proc.poll() is None:
                    proc.kill()
                    proc.wait()
        self.assertEqual(proc.returncode, code, err)
        self.assertFalse(list(self.runtime.glob("*.json")))
        if code:
            self.assertFalse(out)
            self.assertNotIn(b"Traceback", err)
            return err
        self.assertFalse(err)
        return json.loads(out.decode("utf-8"))

    def test_examples(self):
        (self.runtime / "active").write_text(self.session)
        state = dict(project_id=self.project, revision=2, track_names=["Gr\u00fc\u00dfe \U0001f3b5"])
        self.assertEqual(self.cli(reply=dict(result=state)), state)
        self.assertEqual((self.version, self.body), ("v1", "status"))
        self.cli("loop", "1:1", "9:1", "--project", self.project, reply=dict(result={}))
        self.assertEqual((self.version, self.body), ("v2", f"loop {self.project} 1:1 9:1"))
        self.cli("--revision", "2", "add_track", "--project", self.project, "Test vocals",
                 reply=dict(result={"revision": 3}))
        self.assertEqual((self.version, self.body),
                         ("v3", f"edit {self.project} 2 add_track x5465737420766f63616c73"))

    def test_failures(self):
        self.assertIn(b"offline", self.cli("status", code=1))
        self.assertIn(b"project_id", self.cli("play", code=1))
        self.assertIn(b"revision", self.cli("add_track", "Test", "--project", self.project, code=1))
        for args in (("bad_command",), ("status", "--timeout", "never"), ("--unknown",)):
            with self.subTest(args=args):
                self.assertIn(b"usage:", self.cli(*args, code=2))
        (self.runtime / "active").write_text(self.session)
        self.assertIn(b"Bridge: Expired request", self.cli("status", reply=dict(error="Expired request"), code=1))
