"""Opt-in playback tests. Refuse all projects except the included silent fixture."""
import time
import unittest
from uuid import uuid4

from reaper_bridge import request, BridgeError
from tests.live import check_transport, exchange, fixture


class Playback(unittest.TestCase):
    def setUp(self):
        self.before, self.timeline = fixture(self)
        self.target = self.before["project_id"]

    def wait_for(self, predicate):
        deadline = time.monotonic() + 4
        while True:
            status = request()
            self.assertEqual(status["project_id"], self.target)
            if predicate(status):
                return status
            if time.monotonic() >= deadline:
                self.fail(f"Transport did not settle: flags={status['playback']['flags']}, "
                          f"position={status['play_position_seconds']}")

    def refuse_edit(self):
        with self.assertRaisesRegex(BridgeError, "Stop playback"):
            # Unknown GUID even if the guard regresses.
            request("rename_track", "0"*32, "Invalid", project_id=self.target,
                    revision=request()["revision"])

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
        self.assertEqual(timeline["markers"][0]["start_seconds"], 1)
        region, = timeline["regions"]
        self.assertEqual((region["name"], region["start_seconds"], region["end_seconds"]),
                         ("Loop test", 2, 6))
        self.assertTrue(item["takes"][0]["is_midi"])
        self.assertEqual(item["takes"][0]["source_path"], "")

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
        check_transport(self, self.before)
        after = self.send("timeline")
        self.assertEqual(dict(after, revision=self.timeline["revision"]), self.timeline)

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

        def playing(s):
            return s["playback"]["playing"] and not s["playback"]["paused"]

        self.wait_for(lambda s: playing(s) and 2 <= s["play_position_seconds"] < 3.8)
        self.refuse_edit()
        self.send("pause")
        self.wait_for(lambda s: s["playback"]["paused"])
        self.refuse_edit()
        self.send("play")
        self.wait_for(playing)
        self.send("repeat", "off")
        self.send("seek", 0.25)
        self.wait_for(lambda s: playing(s) and s["edit_cursor_seconds"] == 0.25
                      and 0.25 <= s["play_position_seconds"] < 2)
        self.send("halt")
        self.wait_for(lambda s: s["playback"]["flags"] == 0)
        self.assertFalse(self.send("repeat", "off")["repeat_enabled"])
        self.assertEqual(self.send("loop", "clear")["loop_range"]["end_seconds"], 0)


if __name__ == "__main__":
    unittest.main()
