"""Opt-in playback tests. Refuse all projects except the included silent fixture."""
from pathlib import Path
import time
import unittest

from reaper_bridge import request, BridgeError
from tests.live import exchange
from uuid import uuid4

FIXTURE = Path(__file__).with_name("BridgeCheck.RPP").resolve()


class Playback(unittest.TestCase):
    def setUp(self):
        self.before = request()
        self.assertEqual(Path(self.before["project_path"]).resolve(), FIXTURE)
        self.assertEqual(self.before["playback"]["flags"], 0)
        self.assertEqual(self.before["track_count"], 2)
        self.target = self.before["project_id"]

    def send(self, command, *args):
        return request(command, *args, project_id=self.target)

    def test_timeline(self):
        timeline = self.send("timeline")
        music, lyrics = timeline["tracks"]
        self.assertEqual(music["name"], "Grüße")
        item = music["items"][0]
        self.assertEqual(item["start_seconds"], 1)
        self.assertEqual(item["duration_seconds"], 3)
        self.assertAlmostEqual(item["fade_in_seconds"], 0.125)
        self.assertAlmostEqual(item["fade_out_seconds"], 0.25)
        self.assertTrue(item["takes"][0]["active"])
        self.assertEqual(item["takes"][0]["name"], "Silent MIDI")
        self.assertIn("Left foot.", lyrics["items"][0]["notes"])
        self.assertEqual(timeline["markers"][0]["name"], "Count-in")
        self.assertEqual(timeline["regions"][0]["end_seconds"], 6)

    def test_guardrails(self):
        with self.assertRaisesRegex(BridgeError, "Project changed"):
            request("seek", 4, project_id="0"*32)
        with self.assertRaisesRegex(BridgeError, "End must follow"):
            self.send("loop", 3, 1)
        with self.assertRaisesRegex(BridgeError, "Beat outside bar"):
            self.send("seek", "1:5")
        for payload in ("play", "seek " + self.target + " nan", "stop extra"):
            body = f"v2 {int(time.time())+15} {payload}"
            self.assertIn("error", exchange(uuid4().hex, body))
        self.assertEqual(request()["edit_cursor_seconds"], self.before["edit_cursor_seconds"])

    def restore(self):
        self.send("halt")
        self.send("repeat", "on" if self.before["repeat_enabled"] else "off")
        for command, key in [("loop", "loop_range"), ("selection", "time_selection")]:
            span = self.before[key]
            a, b = span["start_seconds"], span["end_seconds"]
            self.send(command, *((a, b) if a < b else ("clear",)))
        self.send("seek", self.before["edit_cursor_seconds"])

    def test_transport(self):
        self.addCleanup(self.restore)
        self.assertEqual(self.send("seek", 0.75)["edit_cursor_seconds"], 0.75)
        self.assertEqual(self.send("seek", "2:2.5")["edit_cursor_seconds"], 2.75)
        span = self.send("selection", 1, 3)["time_selection"]
        self.assertEqual(span, {"start_seconds": 1, "end_seconds": 3})
        self.assertEqual(self.send("selection", "clear")["time_selection"]["end_seconds"], 0)
        span = self.send("loop", "2:1", "3:1")["loop_range"]
        self.assertEqual(span, {"start_seconds": 2, "end_seconds": 4})
        self.assertTrue(self.send("repeat", "on")["repeat_enabled"])
        self.send("seek", 3.8)
        self.send("play")
        time.sleep(0.65)
        status = request()
        self.assertTrue(status["playback"]["playing"])
        self.assertTrue(2 <= status["play_position_seconds"] < 3.8, status)
        self.send("pause")
        self.assertTrue(request()["playback"]["paused"])
        self.send("play")
        self.assertTrue(request()["playback"]["playing"])
        self.send("halt")
        self.assertEqual(request()["playback"]["flags"], 0)
        self.assertFalse(self.send("repeat", "off")["repeat_enabled"])
        self.assertEqual(self.send("loop", "clear")["loop_range"]["end_seconds"], 0)


if __name__ == "__main__":
    unittest.main()
