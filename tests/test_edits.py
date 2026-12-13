import unittest

from reaper_bridge.commands import encode_command
from reaper_bridge.edits import EDIT_ARGS


class EditTests(unittest.TestCase):
    target = "a" * 32
    guid = "{ABCDEF12-3456-789A-BCDE-F123456789AB}"

    def test_require_target_and_revision(self):
        for command in EDIT_ARGS:
            with self.subTest(command=command):
                with self.assertRaisesRegex(ValueError, "project_id"):
                    encode_command(command, (), None, 7)
                for invalid in [None, -1, True, 1.1, "7"]:
                    with self.assertRaisesRegex(ValueError, "revision"):
                        encode_command(command, (), self.target, invalid)

    def test_text_round_trip(self):
        words = 'Right foot.\n"Okay…" 🐾'
        version, wire = encode_command("lyrics", (self.guid, "2:1", 4, words), self.target, 3)
        self.assertEqual(version, "v3")
        self.assertTrue(wire.isascii())
        _, target, rev, op, guid, pos, end, text = wire.split()
        self.assertEqual((target, rev, op, pos, end), (self.target, "3", "lyrics", "2:1", "4"))
        self.assertEqual(guid, "abcdef123456789abcdef123456789ab")
        self.assertEqual(bytes.fromhex(text[1:]).decode(), words)

    def test_reject_input(self):
        for op, args in [
            ("lyrics", (self.guid, 0, 1, "ok", 1, 2)),
            ("lyrics", (self.guid, 0, 1, "bad\0notes")),
            ("add_track", ("two\nlines",)), ("add_track", (" ",)),
            ("rename_track", ("wrong", "Test")), ("move", (self.guid, -1)),
            ("trim", (self.guid, "0:1", 1)), ("split", (self.guid, "1 2")),
            ("import_audio", (self.guid, 0, r"relative.wav")),
            ("import_audio", (self.guid, 0, r"D:\test.rpp")),
            ("import_audio", (self.guid, 0, r"\\server\share\x.wav")),
            ("undo", ("unrelated",)), ("play", ()),
        ]:
            with self.subTest(op=op, args=args), self.assertRaises(ValueError):
                encode_command(op, args, self.target, 7)

    def test_audio_path(self):
        path = r"D:\Music\Grüße 1.mp3"
        _, wire = encode_command("import_audio", (self.guid, 0, path), self.target, 0)
        self.assertEqual(bytes.fromhex(wire.split()[-1][1:]).decode(), path)

    def test_strict_ids_paths_and_positions(self):
        for value in ("-"+"a"*32, "{{"+"a"*32+"}}", "a"*32+"}", "a"*8+"--"+"b"*24):
            with self.subTest(value=value), self.assertRaises(ValueError):
                encode_command("move", (value, 1), self.target, 2)
        with self.assertRaises(ValueError):
            encode_command("import_audio", (self.guid, 0, r"D:\file:stream.wav"), self.target, 2)
        for value in ("1:0", "1000001:1", "1:1025", "1.", "31536001"):
            for command, args, rev in (("move", (self.guid, value), 2), ("seek", (value,), None)):
                with self.subTest(command=command, value=value), self.assertRaises(ValueError):
                    encode_command(command, args, self.target, rev)
        self.assertTrue(encode_command("seek", (1e-6,), self.target)[1].endswith(" 0.000001"))
