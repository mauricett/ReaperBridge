import json
from pathlib import Path
import tempfile
import unittest

from reaper_bridge.client import BridgeError, _decode, request


class ClientTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.active = self.root / "active"
        self.session = "a" * 32
        self.inbox = self.root / (self.session + ".req")

    def test_offline(self):
        with self.assertRaisesRegex(BridgeError, "offline"):
            request(runtime=self.root)

    def test_reject_invalid_session(self):
        self.active.write_text("../outside")
        with self.assertRaisesRegex(BridgeError, "Invalid"):
            request(runtime=self.root)

    def test_busy_slot_untouched(self):
        self.active.write_text(self.session)
        self.inbox.write_bytes(b"other caller")
        with self.assertRaisesRegex(BridgeError, "not submitted"):
            request(runtime=self.root, timeout=0.1)
        self.assertEqual(self.inbox.read_bytes(), b"other caller")
        self.assertFalse(list(self.root.glob("*.tmp")))

    def test_timeout_after_publication(self):
        self.active.write_text(self.session)
        with self.assertRaisesRegex(BridgeError, "outcome unknown"):
            request(runtime=self.root, timeout=0.1)
        self.assertRegex(self.inbox.read_text(), r"^[a-f0-9]{32} v1 \d+ status$")

    def test_envelope(self):
        def read(**fields):
            return _decode(json.dumps(fields), "s", "r")

        for session, rid in [("s", "other"), ("old", "r")]:
            with self.assertRaisesRegex(BridgeError, "mismatch"):
                read(session=session, id=rid, result={})
        with self.assertRaisesRegex(BridgeError, "Expired"):
            read(session="s", id="r", error="Expired")
        with self.assertRaisesRegex(BridgeError, "Malformed"):
            _decode("{", "s", "r")
        result = {"track_names": ['Grüße "🐾"\n\\']}
        self.assertEqual(read(session="s", id="r", result=result), result)

    def test_invalid_inputs(self):
        for command, timeout in [("exec", 1), ("stop", 0), ("status", float("nan"))]:
            with self.assertRaises(ValueError):
                request(command, timeout=timeout, runtime=self.root)

    def test_malformed_envelopes(self):
        for fields in ('"error":null', '"error":"Oops","result":{}', '"result":[]',
                       '"result":{},"result":{}', '"result":{"x":NaN}', '"result":{"x":1e999}'):
            with self.subTest(fields=fields), self.assertRaises(BridgeError):
                _decode('{"id":"r","session":"s",' + fields + '}', "s", "r")
        self.active.write_bytes(b"\xff")
        with self.assertRaisesRegex(BridgeError, "Invalid bridge session"):
            request(runtime=self.root)

    def test_session_change_before_submission(self):
        from unittest.mock import patch
        self.active.write_text(self.session)
        with patch("reaper_bridge.client._session", side_effect=[self.session, "b"*32]):
            with self.assertRaisesRegex(BridgeError, "before submission"):
                request(runtime=self.root)
        self.assertEqual(list(self.root.iterdir()), [self.active])

    def test_oversize_never_queued(self):
        self.active.write_text(self.session)
        for limit, command, args, rev in [(256, "seek", ("0."+"1"*220,), None),
                                           (32768, "lyrics", ("b"*32, 0, 1, "x"*16384), 1)]:
            with self.subTest(command=command), self.assertRaisesRegex(ValueError, str(limit)):
                request(command, *args, project_id="c"*32, revision=rev, runtime=self.root)
            self.assertEqual(list(self.root.iterdir()), [self.active])
