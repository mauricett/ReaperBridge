"""Optional one-shot test of REAPER APIs outside the public command set."""
import os
from pathlib import Path
import subprocess
import time
import unittest
from uuid import uuid4

from reaper_bridge import request
from reaper_bridge.client import RUNTIME
from tests.live import check_transport, fixture


class Host(unittest.TestCase):
    @unittest.skipUnless(os.environ.get("REAPER_EXE"), "Set REAPER_EXE to the running REAPER executable")
    def test_native_undo_and_midi(self):
        state, timeline = fixture(self)
        rid = uuid4().hex
        ticket = RUNTIME / "host-test.req"
        result = RUNTIME / (rid + ".host")
        script = Path(__file__).with_suffix(".lua").resolve()
        with ticket.open("x", encoding="ascii", newline="\n") as f:
            f.write(f"{rid}\n{int(time.time())+10}\n{state['revision']}\n")
        try:
            subprocess.run([os.environ["REAPER_EXE"], "-nonewinst", script], timeout=15, check=True)
            end = time.monotonic() + 12
            while not result.exists():
                if time.monotonic() > end:
                    self.fail("No host reply. Inspect the fixture before continuing.")
                time.sleep(0.05)
            message = result.read_text(encoding="utf-8")
            self.assertEqual(message, "ok", message)
        finally:
            ticket.unlink(missing_ok=True)
            result.unlink(missing_ok=True)
            check_transport(self, state)
            after = request("timeline", project_id=state["project_id"])
            self.assertEqual(dict(after, revision=timeline["revision"]), timeline)


if __name__ == "__main__":
    unittest.main()
