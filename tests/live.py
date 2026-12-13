"""Opt-in integration tests. Run with python -m tests.live against an idle bridge."""
from concurrent.futures import ThreadPoolExecutor
import json
import time
import unittest
from uuid import uuid4

from reaper_bridge.client import request, RUNTIME, _session


def exchange(rid, body):
    session = _session(RUNTIME)
    tmp = RUNTIME / f"{rid}.test"
    tmp.write_bytes(f"{rid} {body}".encode("ascii"))
    tmp.rename(RUNTIME / f"{session}.req")
    path = RUNTIME / f"{session}.{rid}.json"
    end = time.monotonic() + 4
    while not path.exists():
        if time.monotonic() > end:
            raise TimeoutError(rid)
        time.sleep(0.02)
    reply = json.loads(path.read_bytes())
    path.unlink()
    assert reply["id"] == rid and reply["session"] == session
    return reply


class Live(unittest.TestCase):
    def test_protocol(self):
        future = int(time.time()) + 30
        for body, error in [("v1 1 status", "Expired"), ("v3 1 status", "Invalid"),
                            (f"v1 {future} unknown", "Unknown")]:
            self.assertIn(error, exchange(uuid4().hex, body)["error"])
        rid = uuid4().hex
        body = f"v1 {future} status"
        self.assertIn("result", exchange(rid, body))
        self.assertIn("Duplicate", exchange(rid, body)["error"])

    def test_concurrent(self):
        with ThreadPoolExecutor(max_workers=6) as pool:
            for status in pool.map(request, ["status"] * 12):
                self.assertEqual(status["track_count"], len(status["track_names"]))
                self.assertIsInstance(status["track_names"], list)
                self.assertIsInstance(status["playback"]["playing"], bool)
                self.assertGreater(status["tempo_bpm"], 0)


if __name__ == "__main__":
    unittest.main()
