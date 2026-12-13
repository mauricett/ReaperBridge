"""Opt-in integration tests. Run with python -m tests.live against an idle bridge."""
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import json
import time
import unittest
from uuid import uuid4

from reaper_bridge.client import request, RUNTIME, _session


FIXTURE = Path(__file__).with_name("BridgeCheck.RPP").resolve()
TRANSPORT = ("playback", "repeat_enabled", "time_selection", "loop_range", "edit_cursor_seconds")


def fixture(case):
    state = request()
    if Path(state["project_path"]).resolve() != FIXTURE:
        case.fail("Open a fresh tests/BridgeCheck.RPP tab and leave it stopped")
    case.assertEqual(state["playback"]["flags"], 0)
    case.assertEqual(state["track_names"], ["Gr\u00fc\u00dfe", "Lyrics"])
    target = state["project_id"]
    timeline = request("timeline", project_id=target)
    case.assertEqual(timeline["revision"], state["revision"])
    music, words = timeline["tracks"]
    case.assertEqual([len(t["items"]) for t in (music, words)], [1, 1])
    case.assertEqual(words["items"][0]["takes"], [])
    item = music["items"][0]
    case.assertEqual(len(item["takes"]), 1)
    case.assertTrue(item["takes"][0]["is_midi"])
    case.assertEqual(request("midi_notes", item["guid"], project_id=target)["note_count"], 0)
    for track in (music, words):
        case.assertEqual(request("track_fx", track["guid"], project_id=target)["effects"], [])
    return state, timeline


def check_transport(case, before):
    state = request()
    case.assertEqual(state["project_id"], before["project_id"])
    for key in TRANSPORT:
        case.assertEqual(state[key], before[key], key)


def exchange(rid, body):
    session = _session(RUNTIME)
    tmp = RUNTIME / f"{rid}.test"
    tmp.write_bytes(f"{rid} {body}".encode("ascii"))
    try:
        tmp.rename(RUNTIME / f"{session}.req")
    finally:
        tmp.unlink(missing_ok=True)
    path = RUNTIME / f"{session}.{rid}.json"
    end = time.monotonic() + 4
    while not path.exists():
        if time.monotonic() > end:
            raise TimeoutError(rid)
        time.sleep(0.02)
    reply = json.loads(path.read_bytes())
    path.unlink()
    if reply["id"] != rid or reply["session"] != session:
        raise AssertionError("Mismatched reply")
    return reply


class Live(unittest.TestCase):
    def test_protocol(self):
        future = int(time.time()) + 30
        for body, error in [("v1 1 status", "Expired"), ("v4 1 status", "Invalid"),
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
