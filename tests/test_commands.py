import unittest

from reaper_bridge.commands import TRANSPORT, encode_command


class CommandTests(unittest.TestCase):
    project = "a" * 32

    def test_require_target(self):
        for command in TRANSPORT:
            with self.subTest(command=command), self.assertRaisesRegex(ValueError, "project_id"):
                encode_command(command, (), None)

    def test_legacy(self):
        for command in ("status", "stop"):
            self.assertEqual(encode_command(command, (), None), ("v1", command))
        self.assertEqual(encode_command("timeline", (), None), ("v2", "timeline"))

    def test_positions(self):
        for command, args in [("loop", ("1:1", "9:1")), ("selection", (0, 3.5)),
                              ("repeat", ("off",)), ("seek", ("3:2.5",)),
                              ("selection", ("clear",)), ("halt", ())]:
            self.assertEqual(encode_command(command, args, self.project),
                             ("v2", " ".join([command, self.project, *map(str, args)])))

    def test_reject_bad_requests(self):
        for command, args in [("seek", ("1 2",)), ("seek", (-1,)), ("seek", ("nan",)),
                              ("seek", ("0:1",)), ("play", ("now",)), ("loop", (1,)),
                              ("selection", ("clear", "1")), ("repeat", ("toggle",)),
                              ("record", ()), ("timeline", ("file",)), ("stop", ())]:
            with self.subTest(command=command, args=args), self.assertRaises(ValueError):
                encode_command(command, args, self.project)
