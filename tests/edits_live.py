"""Run with python -m tests.edits_live -v on an idle, disposable BridgeCheck tab."""
from concurrent.futures import ThreadPoolExecutor
from hashlib import sha256
from pathlib import Path
import time
import unittest
from uuid import uuid4
import wave

from reaper_bridge import BridgeError, request
from reaper_bridge.client import RUNTIME
from reaper_bridge.music import Note, Project
from tests.live import check_transport, exchange, fixture


class Edits(unittest.TestCase):
    def setUp(self):
        self.state, self.before = fixture(self)
        self.target = self.state["project_id"]
        self.rev = self.before["revision"]
        self.stack = []
        self.addCleanup(self.restore)

    def snapshot(self):
        return request("timeline", project_id=self.target)

    def edit(self, op, *args):
        try:
            result = request(op, *args, project_id=self.target, revision=self.rev)
        except BridgeError as error:
            if str(error).endswith(" (undone)"):
                # The bridge confirmed its own rollback. Inspect the same tab
                # before cleanup, which still checks the exact top undo label.
                self.rev = self.snapshot()["revision"]
            raise
        self.stack.append(result["edit_id"])
        self.rev = result["revision"]
        self.assertTrue(result["undo_available"], f"No matching undo point for {op}")
        self.assertIn(result["edit_id"], result["undo_label"])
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
        check_transport(self, self.state)

    def read(self, command, *args):
        return Project(dict(project_id=self.target, revision=self.rev)).read(command, *args)

    def test_competing_edits(self):
        def attempt(name):
            try:
                return request("add_track", name, project_id=self.target, revision=self.rev)
            except BridgeError as error:
                return str(error)

        with ThreadPoolExecutor(max_workers=2) as pool:
            outcomes = list(pool.map(attempt, ["First", "Second"]))
        for result in outcomes:
            if isinstance(result, dict):
                self.stack.append(result["edit_id"])
                self.rev = result["revision"]
        self.assertEqual(len(self.stack), 1)
        self.assertIn("revision", next(r for r in outcomes if isinstance(r, str)))
        tracks = self.snapshot()["tracks"]
        self.assertEqual(len(tracks), 3)
        self.assertEqual(tracks[-1]["guid"], next(r["track_guid"] for r in outcomes if isinstance(r, dict)))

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
        self.edit("move", item, 1)
        moved = self.snapshot()["tracks"][-2]["items"][0]
        self.assertEqual(moved["start_seconds"], 1)
        self.assertEqual(moved["takes"][0]["name"], path.name)
        self.assertEqual(moved["takes"][0]["play_rate"], 1)
        for pos in (1, 5):
            with self.assertRaisesRegex(BridgeError, "outside"):
                self.edit("split", item, pos)
        with self.assertRaisesRegex(BridgeError, "shorten"):
            self.edit("trim", item, 0, 3)
        self.edit("move", item, 3, dest)
        self.assertEqual(self.snapshot()["tracks"][-2]["items"], [])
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
        self.assertEqual(right["duration_seconds"], 1.5)
        self.assertEqual(right["takes"][0]["offset_seconds"], 2)
        self.assertEqual(left["takes"][0]["offset_seconds"], 0.5)
        self.undo()
        self.assertEqual(self.snapshot()["tracks"][-1]["items"], [row])
        self.assertEqual(sha256(path.read_bytes()).digest(), digest)

    def test_aiff(self):
        # One second of 16-bit mono silence at 44100 Hz. Standard AIFF uses
        # an 80-bit extended sample rate, here 0x400e ac44 0000 0000 0000.
        samples = bytes(88200)
        comm = bytes.fromhex("0001 0000ac44 0010 400eac44000000000000")
        body = (b"AIFFCOMM" + (18).to_bytes(4, "big") + comm +
                b"SSND" + (len(samples)+8).to_bytes(4, "big") + bytes(8) + samples)
        audio = b"FORM" + len(body).to_bytes(4, "big") + body
        path = RUNTIME / f"{uuid4().hex}.aiff"
        path.write_bytes(audio)
        track = self.edit("add_track", "AIFF")["track_guid"]
        self.edit("import_audio", track, 0, path)
        row = self.snapshot()["tracks"][-1]["items"][0]
        self.assertEqual(row["duration_seconds"], 1)
        self.assertEqual(Path(row["takes"][0]["source_path"]), path)
        self.undo()
        self.assertEqual(path.read_bytes(), audio)

    def test_midi(self):
        track = self.edit("add_track", "Test MIDI")["track_guid"]
        clip = self.edit("create_midi", track, "1:1", "3:1")
        item, take = clip["item_guid"], clip["take_guid"]

        def notes():
            return request("midi_notes", item, project_id=self.target)["notes"]

        self.assertEqual(notes(), [])
        with self.assertRaisesRegex(BridgeError, "GUID"):
            self.edit("insert_notes", item, uuid4().hex, 0, 1, 60, 90, 1)
        with self.assertRaisesRegex(BridgeError, "outside"):
            self.edit("insert_notes", item, take, 0, 1, 60, 90, 1, 1, 5, 64, 90, 1)
        self.assertEqual(notes(), [])
        self.edit("insert_notes", item, take, "1:1", "1:2", 60, 80, 1, 1, 2, 64, 90, 16)
        original = notes()
        self.assertEqual([(n["pitch"], n["velocity"], n["channel"]) for n in original],
                         [(60, 80, 1), (64, 90, 16)])
        self.assertAlmostEqual(original[0]["end_seconds"], 0.5)
        self.edit("set_notes", item, take, 0, 2, 3, 67, 110, 2)
        self.assertEqual([n["pitch"] for n in notes()], [64, 67])
        self.edit("delete_notes", item, take, 0, 1)
        self.assertEqual(notes(), [])
        self.undo()
        self.undo()
        self.assertEqual(notes(), original)

    def test_chord_and_crossing(self):
        track = self.edit("add_track", "Chord")["track_guid"]
        clip = self.edit("create_midi", track, "1:1", "3:1")
        item, take = clip["item_guid"], clip["take_guid"]

        def notes():
            return self.read("midi_notes", item)["notes"]

        with self.assertRaisesRegex(BridgeError, "tick"):
            self.edit("insert_notes", item, take, 0, 0.000001, 60, 90, 1)
        self.edit("insert_notes", item, take, 0, 1, 0, 1, 1, 0, 2, 127, 127, 16,
                  0, 1, 0, 80, 2, "1:1.5", "1:2", 64, 90, 1, 3, 4, 67, 87, 2)
        original = notes()
        self.assertCountEqual([(n["pitch"], n["velocity"], n["channel"]) for n in original],
                              [(0, 1, 1), (127, 127, 16), (0, 80, 2), (64, 90, 1), (67, 87, 2)])
        self.assertEqual(original[-1]["end_seconds"], 4)
        self.assertEqual(original[-2]["start_seconds"], 0.25)
        with self.assertRaisesRegex(BridgeError, "Overlapping"):
            self.edit("insert_notes", item, take, 2, 3, 65, 90, 1, 0.5, 1, 0, 80, 2)
        self.assertEqual(notes(), original)
        self.edit("set_notes", item, take, 3, 2, 3, 71, 72, 4, 4, 0.5, 1, 61, 62, 3)
        changed = notes()
        self.assertEqual(changed[:3], original[:3])
        self.assertEqual([(n["start_seconds"], n["end_seconds"], n["pitch"], n["velocity"],
                           n["channel"], n["muted"], n["selected"]) for n in changed[3:]],
                         [(0.5, 1, 61, 62, 3, False, False), (2, 3, 71, 72, 4, False, False)])
        self.undo()
        self.assertEqual(notes(), original)

    def test_note_pages(self):
        track = self.edit("add_track", "Pages")["track_guid"]
        clip = self.edit("create_midi", track, 0, 33)
        ids = clip["item_guid"], clip["take_guid"]
        fields = [v for i in range(256) for v in Note(i/8, (i+1)/8, "C4", i%127+1).fields()]
        self.edit("insert_notes", *ids, *fields)
        self.edit("insert_notes", *ids, 32, 33, 60, 64, 1)
        page = self.read("midi_notes", ids[0])
        self.assertEqual(page["next_offset"], 256)
        project = Project(page)
        notes = project.rows("midi_notes", ids[0])
        self.assertEqual([n["index"] for n in notes], list(range(257)))
        self.assertEqual([n["start_seconds"] for n in notes], [i/8 for i in range(257)])
        self.edit("delete_notes", *ids, 256, 0, 128)
        with self.assertRaisesRegex(BridgeError, "Project changed"):
            project.rows("midi_notes", ids[0])
        remaining = self.read("midi_notes", ids[0])["notes"]
        self.assertEqual([n["start_ppq"] for n in remaining],
                         [n["start_ppq"] for n in notes if n["index"] not in (0, 128, 256)])
        self.undo()
        self.assertEqual(Project(self.snapshot()).rows("midi_notes", ids[0]), notes)

    def stock(self, name):
        plugins = Project(self.before).rows("installed_fx")
        self.assertEqual([p["index"] for p in plugins], list(range(len(plugins))))
        matches = [p for p in plugins if p["name"] == name]
        if len(matches) != 1:
            self.skipTest(f"Expected a unique stock {name}")
        return name

    def test_preset(self):
        eq = self.stock("VST: ReaEQ (Cockos)")
        track = self.edit("add_track", "Test EQ")["track_guid"]
        fx = self.edit("add_fx", track, eq)["fx_guid"]
        before = self.read("fx_params", track, fx)
        preset = "stock - Basic 11 band"
        try:
            self.edit("fx_preset", track, fx, preset)
        except BridgeError as error:
            if "Cannot load preset" not in str(error):
                raise
            self.assertEqual(self.read("fx_params", track, fx)["params"], before["params"])
            self.skipTest(f"ReaEQ preset unavailable: {preset}")
        loaded = self.read("fx_params", track, fx)
        self.assertEqual(loaded["preset"], preset)
        self.assertGreaterEqual(loaded["param_count"], 33)
        self.assertEqual(loaded["fx_guid"], fx)
        self.undo()
        restored = self.read("fx_params", track, fx)
        self.assertEqual(restored["params"], before["params"])
        self.assertEqual(restored["preset"], before["preset"])

    def test_fx(self):
        synth = self.stock("VSTi: ReaSynth (Cockos)")
        track = self.edit("add_track", "Test synth")["track_guid"]

        def effects():
            return request("track_fx", track, project_id=self.target)["effects"]

        self.assertEqual(effects(), [])
        with self.assertRaisesRegex(BridgeError, "exact name"):
            self.edit("add_fx", track, uuid4().hex)
        fx = self.edit("add_fx", track, synth)["fx_guid"]
        self.assertEqual(effects()[0]["fx_guid"], fx)

        def params():
            return request("fx_params", track, fx, project_id=self.target)["params"]

        original = params()
        before = original[0]["value"]
        self.assertTrue(original[0]["ident"])
        self.assertEqual(original[0]["name"], "Attack")
        discrete = next(p for p in original if p["name"] == "Legacy oscillator mode")
        i, switch = discrete["index"], int(not discrete["value"])
        result = self.edit("set_fx_params", track, fx, 0, 1, 1, 0, i, switch)
        actual = params()
        self.assertEqual(result["params"], [actual[0], actual[1], actual[i]])
        self.assertEqual([p["value"] for p in result["params"]], [1, 0, switch])
        self.undo()
        self.assertEqual(params(), original)
        with self.assertRaisesRegex(BridgeError, "range"):
            self.edit("set_fx_params", track, fx, 0, 0.3, 999999, 0)
        self.assertEqual(params()[0]["value"], before)
        value = 0.25 if before > 0.5 else 0.75
        result = self.edit("set_fx_params", track, fx, 0, value)
        self.assertAlmostEqual(params()[0]["value"], value, places=4)
        self.assertEqual(result["params"][0]["value"], params()[0]["value"])
        self.edit("enable_fx", track, fx, "off")
        self.assertFalse(effects()[0]["enabled"])
        self.edit("enable_fx", track, fx, "on")
        self.assertTrue(effects()[0]["enabled"])
        self.undo()
        self.assertFalse(effects()[0]["enabled"])
        self.edit("remove_fx", track, fx)
        self.assertEqual(effects(), [])
        self.undo()
        self.assertEqual(effects()[0]["fx_guid"], fx)
        self.undo()
        self.assertTrue(effects()[0]["enabled"])
        self.undo()
        self.assertAlmostEqual(params()[0]["value"], before)
        self.assertFalse(request("fx_points", track, fx, 0, project_id=self.target)["exists"])
        with self.assertRaisesRegex(BridgeError, "increasing"):
            self.edit("add_fx_curve", track, fx, 0, 0, 0.1, 2, 0.9, "2:1", 0.5)
        self.assertFalse(self.read("fx_points", track, fx, 0)["exists"])
        self.edit("add_fx_curve", track, fx, 0, 0, 0.1, "1:2.5", 0.3, 2, 0.9)
        points = request("fx_points", track, fx, 0, project_id=self.target)["points"]
        self.assertEqual([(p["time_seconds"], p["shape"]) for p in points],
                         [(0, 0), (0.75, 0), (2, 0)])
        for point, expected in zip(points, (0.1, 0.3, 0.9), strict=True):
            self.assertAlmostEqual(point["value"], expected)
        with self.assertRaisesRegex(BridgeError, "already"):
            self.edit("add_fx_curve", track, fx, 0, 1, 0.5)
        self.undo()
        self.assertFalse(self.read("fx_points", track, fx, 0)["exists"])
        second = self.edit("add_fx", track, synth)["fx_guid"]
        self.assertNotEqual(second, fx)
        self.edit("move_fx", track, second, 0)
        self.assertEqual([x["fx_guid"] for x in effects()], [second, fx])
        self.edit("move_fx", track, second, 1)
        self.assertEqual([x["fx_guid"] for x in effects()], [fx, second])

    def test_mixer(self):
        track = self.edit("add_track", "Test source")["track_guid"]
        bus = self.edit("add_track", "Test bus")["track_guid"]
        self.edit("set_mix", track, 0.5, 0.25)
        row = request("track_mix", track, project_id=self.target)
        self.assertEqual((row["gain"], row["pan"]), (0.5, 0.25))
        send = self.edit("add_send", track, bus, 0.25)["sends"][0]
        self.assertEqual((send["destination_guid"], send["midi_flags"]), (bus, 31))
        with self.assertRaisesRegex(BridgeError, "feedback"):
            self.edit("add_send", bus, track, 0.3)
        self.assertEqual(self.edit("send_gain", track, bus, 0.5)["sends"][0]["gain"], 0.5)
        self.assertEqual(self.edit("remove_send", track, bus)["sends"], [])

    def test_routing(self):
        a, b, c = [self.edit("add_track", name)["track_guid"] for name in ("One", "Two", "Bus")]
        for gain, pan in ((0, 1), (1, 0)):
            self.edit("set_mix", a, gain, pan)
            state = self.read("track_mix", a)
            self.assertEqual((state["gain"], state["pan"]), (gain, pan))
        with self.assertRaisesRegex(BridgeError, "same track"):
            self.edit("add_send", a, a, 1)
        self.edit("add_send", a, b, 0)
        self.edit("add_send", b, c, 0.5)
        with self.assertRaisesRegex(BridgeError, "already"):
            self.edit("add_send", a, b, 0)
        with self.assertRaisesRegex(BridgeError, "feedback"):
            self.edit("add_send", c, a, 1)
        self.edit("add_send", a, c, 1)
        original = self.read("track_mix", a)
        first, second = original["sends"]
        self.assertTrue(original["main_send"])
        self.assertEqual((first["destination_guid"], first["gain"]), (b, 0))
        self.assertEqual((second["destination_guid"], second["gain"]), (c, 1))
        self.assertEqual((first["mode"], first["source_channels"], first["destination_channels"],
                          first["midi_flags"]), (0, 0, 0, 31))
        self.edit("send_gain", a, b, 0.25)
        self.assertEqual(self.read("track_mix", a)["sends"], [dict(first, gain=0.25), second])
        self.edit("remove_send", a, b)
        self.assertEqual(self.read("track_mix", a)["sends"], [second])
        self.undo()
        self.undo()
        self.assertEqual(self.read("track_mix", a)["sends"], original["sends"])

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
