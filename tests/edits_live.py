"""Run with python -m tests.edits_live -v on an idle, disposable BridgeCheck tab."""
from hashlib import sha256
from pathlib import Path
import time
import unittest
from uuid import uuid4
import wave

from reaper_bridge import BridgeError, request
from reaper_bridge.client import RUNTIME
from tests.live import exchange

FIXTURE = Path(__file__).with_name("BridgeCheck.RPP").resolve()


class Edits(unittest.TestCase):
    def setUp(self):
        state = request()
        self.assertEqual(Path(state["project_path"]).resolve(), FIXTURE)
        self.assertEqual(state["track_names"], ["Grüße", "Lyrics"])
        self.assertEqual(state["playback"]["flags"], 0)
        self.target = state["project_id"]
        self.before = self.snapshot()
        self.assertEqual([len(t["items"]) for t in self.before["tracks"]], [1, 1])
        self.rev = self.before["revision"]
        self.stack = []
        self.addCleanup(self.restore)

    def snapshot(self):
        return request("timeline", project_id=self.target)

    def edit(self, op, *args):
        result = request(op, *args, project_id=self.target, revision=self.rev)
        self.stack.append(result["edit_id"])
        self.rev = result["revision"]
        return result

    def undo(self):
        result = request("undo", self.stack[-1], project_id=self.target, revision=self.rev)
        self.assertEqual(result["undone"], self.stack.pop())
        self.rev = result["revision"]

    def restore(self):
        while self.stack:
            self.undo()
        original = dict(self.before)
        after = self.snapshot()
        for row in (original, after):
            row.pop("revision")
        self.assertEqual(original, after)

    def test_tracks_and_lyrics(self):
        old = self.rev
        track = self.edit("add_track", "Test vocals")["track_guid"]
        with self.assertRaisesRegex(BridgeError, "revision"):
            request("rename_track", track, "Stale", project_id=self.target, revision=old)
        self.edit("rename_track", track, "Bühne 🐾")
        with self.assertRaisesRegex(BridgeError, "latest"):
            request("undo", self.stack[0], project_id=self.target, revision=self.rev)
        with self.assertRaisesRegex(BridgeError, "end must follow"):
            self.edit("lyrics", track, 0, 1, "Valid", 4, 3, "Invalid")
        self.assertEqual(self.snapshot()["tracks"][-1]["items"], [])
        result = self.edit("lyrics", track, "1:1", "1:2", "Left foot.", 0.5, 1,
                           'Right foot.\n"Okay…" 🐾')
        row = self.snapshot()["tracks"][-1]
        self.assertEqual(row["name"], "Bühne 🐾")
        self.assertEqual([it["guid"] for it in row["items"]], result["item_guids"])
        self.assertEqual(row["items"][0]["duration_seconds"], 0.5)
        self.assertEqual(row["items"][1]["notes"].splitlines(), ["Right foot.", '"Okay…" 🐾'])
        self.undo()
        self.assertEqual(self.snapshot()["tracks"][-1]["items"], [])

    def test_audio(self):
        # Keep the generated WAV available for REAPER undo/redo until runtime cleanup.
        path = RUNTIME / f"Stille ä {uuid4().hex}.wav"
        with wave.open(str(path), "wb") as wav:
            wav.setparams((1, 2, 44100, 0, "NONE", "NONE"))
            wav.writeframes(bytes(44100 * 2 * 4))
        digest = sha256(path.read_bytes()).digest()
        track = self.edit("add_track", "Source")["track_guid"]
        dest = self.edit("add_track", "Destination")["track_guid"]
        result = self.edit("import_audio", track, "2:1", path)
        self.assertEqual(result["duration_seconds"], 4)
        item = result["item_guid"]
        self.edit("move", item, 3, dest)
        self.edit("trim", item, 3.5, 6.5)
        row = self.snapshot()["tracks"][-1]["items"][0]
        self.assertEqual(row["start_seconds"], 3.5)
        self.assertEqual(row["duration_seconds"], 3)
        self.assertEqual(row["takes"][0]["offset_seconds"], 0.5)
        self.assertEqual(Path(row["takes"][0]["source_path"]), path)
        split = self.edit("split", item, 5)
        left, right = self.snapshot()["tracks"][-1]["items"]
        self.assertEqual((left["guid"], right["guid"]), (split["left_guid"], split["right_guid"]))
        self.assertEqual(right["start_seconds"], 5)
        self.assertEqual(left["duration_seconds"], 1.5)
        self.assertEqual(sha256(path.read_bytes()).digest(), digest)

    def test_duplicate_edit(self):
        rid = uuid4().hex
        name = "Exactly once".encode().hex()
        body = f"v3 {int(time.time())+15} edit {self.target} {self.rev} add_track x{name}"
        first = exchange(rid, body)["result"]
        self.stack.append(first["edit_id"])
        self.rev = first["revision"]
        self.assertIn("Duplicate", exchange(rid, body)["error"])
        self.assertEqual([t["name"] for t in self.snapshot()["tracks"]].count("Exactly once"), 1)

    def test_refusals(self):
        track = self.before["tracks"][0]
        with self.assertRaisesRegex(BridgeError, "Project changed"):
            request("add_track", "Wrong tab", project_id="0"*32, revision=self.rev)
        with self.assertRaisesRegex(BridgeError, "not found"):
            self.edit("rename_track", uuid4().hex, "Missing")
        with self.assertRaisesRegex(BridgeError, "Trim supports"):
            self.edit("trim", track["items"][0]["guid"], 2, 3)
        with self.assertRaisesRegex(BridgeError, "not found"):
            self.edit("import_audio", track["guid"], 0, RUNTIME / f"{uuid4().hex}.wav")
        self.assertEqual(self.snapshot()["revision"], self.rev)


if __name__ == "__main__":
    unittest.main()
