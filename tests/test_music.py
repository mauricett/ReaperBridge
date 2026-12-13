import unittest
from unittest.mock import patch

from reaper_bridge import BridgeError
from reaper_bridge.commands import encode_command
from reaper_bridge.music import Note, Project, midi_pitch


class Music(unittest.TestCase):
    project, track, fx = "a"*32, "b"*32, "c"*32

    def test_reads(self):
        for command, args in [("installed_fx", ()), ("installed_fx", (128,)),
                              ("track_fx", (self.track,)), ("fx_params", (self.track, self.fx)),
                              ("fx_params", (self.track, self.fx, 256)),
                              ("midi_notes", (self.track, 0))]:
            with self.subTest(command=command):
                version, text = encode_command(command, args, self.project)
                self.assertEqual(version, "v2")
                self.assertEqual(text.split(), [command, self.project, *map(str, args)])
                with self.assertRaises(ValueError):
                    encode_command(command, args, None)
                with self.assertRaises(ValueError):
                    encode_command(command, args, self.project, 1)

    def test_bad_reads(self):
        for command, args in [("track_fx", ()), ("track_fx", (self.track, 1)),
                              ("installed_fx", (-1,)), ("fx_params", (self.track,)),
                              ("midi_notes", (self.track, "1 2"))]:
            with self.subTest(command=command), self.assertRaises(ValueError):
                encode_command(command, args, self.project)

    def test_batches(self):
        ids = self.track, self.fx
        for command, fields, limit in [
            ("set_fx_params", (0, 0.000001), 128),
            ("insert_notes", ("1:1", "1:1.5", 0, 127, 16), 256),
            ("set_notes", (0, 1, 2, 127, 1, 1), 256),
            ("delete_notes", (0,), 256),
        ]:
            with self.subTest(command=command):
                records = tuple(v for i in range(limit) for v in
                                (fields if command=="insert_notes" else (i, *fields[1:])))
                version, text = encode_command(command, ids + records, self.project, 5)
                self.assertEqual(version, "v3")
                self.assertIn("0.000001" if command=="set_fx_params" else command, text)
                for bad in [(), fields[:-1], records+fields]:
                    with self.assertRaises(ValueError):
                        encode_command(command, ids + bad, self.project, 5)

    def test_bad_edits(self):
        ids = self.track, self.fx
        for command, args in [
            ("add_fx", (self.track, "Synth\n")), ("remove_fx", (self.track,)),
            ("enable_fx", (*ids, "toggle")), ("fx_preset", (*ids, "")),
            ("create_midi", (self.track, -1, 1)),
            ("set_fx_params", (*ids, 0, 0.1, "00", 0.2)),
            ("set_fx_params", (*ids, 1, float("nan"))),
            ("set_fx_params", (*ids, 1, "1.0000000000000001")),
            ("set_fx_params", (*ids, 1, -0.01)),
            ("insert_notes", (*ids, 0, 1, 128, 100, 1)),
            ("insert_notes", (*ids, 0, 1, 60, 0, 1)),
            ("insert_notes", (*ids, 0, 1, 60, 100, 17)),
            ("set_notes", (*ids, -1, 0, 1, 60, 100, 1)),
            ("delete_notes", (*ids, 2, 2)),
        ]:
            with self.subTest(command=command, args=args), self.assertRaises(ValueError):
                encode_command(command, args, self.project, 0)

    def test_pitch(self):
        for name, value in [("C-1", 0), ("F#2", 42), ("Gb2", 42), ("c4", 60), ("G9", 127)]:
            self.assertEqual(midi_pitch(name), value)
        for bad in ["H1", "Cb-1", "G#9", 128, True]:
            with self.assertRaises(ValueError):
                midi_pitch(bad)

    def test_mix_and_automation(self):
        ids = self.track, self.fx
        for command, args in [("add_fx_curve", (*ids, 0, "1:1", 0.1, "2:1", 1)),
                              ("set_mix", (self.track, 0.5, 0.5)), ("move_fx", (*ids, 0)),
                              ("add_send", (*ids, 0.5)), ("send_gain", (*ids, 0)),
                              ("remove_send", ids)]:
            self.assertEqual(encode_command(command, args, self.project, 0)[0], "v3")
            with self.assertRaises(ValueError):
                encode_command(command, args[:-1], self.project, 0)
        for command, args in [("fx_points", (*ids, 0)), ("track_mix", (self.track,))]:
            self.assertEqual(encode_command(command, args, self.project)[0], "v2")
            with self.assertRaises(ValueError):
                encode_command(command, (*args, 1), self.project)

    @patch("reaper_bridge.music.request")
    def test_session(self, call):
        s = Project(dict(project_id=self.project, revision=4))
        clip = dict(item_guid=self.track, take_guid=self.fx)
        call.return_value = {"revision": 6}
        s.insert_notes(clip, [Note("1:1", "1:2", "C4")])
        call.assert_called_once_with("insert_notes", self.track, self.fx, "1:1", "1:2",
                                     60, 100, 1, revision=4, project_id=self.project, timeout=4.0)
        self.assertEqual(s.revision, 6)
        call.side_effect = BridgeError("Timeout")
        with self.assertRaises(BridgeError):
            s.delete_notes(clip, [1])
        self.assertEqual(call.call_count, 2)
        self.assertEqual(s.revision, 6)

    @patch("reaper_bridge.music.request")
    def test_pages(self, call):
        state = dict(project_id=self.project, revision=1)
        s = Project(state)
        first = dict(state, params=[1], next_offset=1)
        last = dict(state, params=[2])
        call.side_effect = [first, last]
        self.assertEqual(s.rows("fx_params", self.track, self.fx), [1, 2])
        call.side_effect = [first, dict(last, revision=2)]
        with self.assertRaises(BridgeError):
            s.rows("fx_params", self.track, self.fx)
        self.assertEqual(s.revision, 1)

    @patch("reaper_bridge.music.request")
    def test_helpers(self, call):
        project = Project(dict(project_id=self.project, revision=8))
        clip = dict(item_guid=self.track, take_guid=self.fx)
        call.return_value = {"revision": 12}
        project.set_notes(clip, {1: Note(0, 1, "B#3", 1, 16), 0: Note(1, 2, "Cb4")})
        call.assert_called_with("set_notes", self.track, self.fx, 1, 0, 1, 60, 1, 16,
                                0, 1, 2, 59, 100, 1, project_id=self.project, revision=8, timeout=4.0)
        call.return_value = {"revision": 13}
        project.set_fx_params(self.track, self.fx, {3: 0.5, 0: 1})
        call.assert_called_with("set_fx_params", self.track, self.fx, 3, 0.5, 0, 1,
                                project_id=self.project, revision=12, timeout=4.0)
        call.return_value = {"revision": True}
        with self.assertRaises(BridgeError):
            project.delete_notes(clip, [0])
        self.assertEqual(project.revision, 13)
        self.assertEqual(call.call_count, 3)

    @patch("reaper_bridge.music.request")
    def test_bad_pages(self, call):
        state = dict(project_id=self.project, revision=1)
        project = Project(state)
        for change in (dict(project_id=self.fx), dict(revision=True), dict(notes=None),
                       dict(next_offset=0), dict(next_offset=2), dict(next_offset=True),
                       dict(notes=[], next_offset=1), dict(truncated=True)):
            call.return_value = dict(dict(state, notes=[{}]), **change)
            with self.subTest(change=change), self.assertRaises(BridgeError):
                project.rows("midi_notes", self.track)
        self.assertEqual(call.call_count, 8)
        for method, args in [(project.edit, ("play",)), (project.read, ("add_track",)),
                             (project.rows, ("track_mix", self.track)),
                             (project.rows, ("midi_notes", self.track, 0))]:
            with self.assertRaises(ValueError):
                method(*args)
        self.assertEqual(call.call_count, 8)
