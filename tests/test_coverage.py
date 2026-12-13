"""Keep the coverage table tied to registered commands and runnable tests."""
from pathlib import Path
import re
import unittest

from reaper_bridge.commands import COMMANDS
from tests import edits_live, host_live, live, test_lua, test_commands, test_cli, transport_live


class Coverage(unittest.TestCase):
    def test_matrix(self):
        names = set()
        for module in (edits_live, host_live, live, test_lua, test_commands, test_cli, transport_live):
            for suite in unittest.defaultTestLoader.loadTestsFromModule(module):
                names.update(test.id().split(".")[-1] for test in suite)
        commands = []
        for line in Path(__file__).with_name("COVERAGE.md").read_text("utf-8").splitlines():
            if line.startswith("| `"):
                _, ops, methods, evidence, _ = line.split("|")
                commands.extend(re.findall(r"`(\w+)`", ops))
                tests = re.findall(r"`(\w+)`", methods)
                self.assertTrue(tests and evidence.strip(), line)
                self.assertFalse(set(tests) - names, line)
        self.assertCountEqual(commands, COMMANDS)
