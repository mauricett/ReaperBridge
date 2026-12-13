"""Small helpers for composing against an explicitly inspected project snapshot."""
from dataclasses import dataclass
import re

from .client import BridgeError, request
from .edits import EDIT_ARGS, READ_ARGS


def midi_pitch(value):
    """Integer pitch or scientific pitch notation, with middle C = C4 = 60."""
    if isinstance(value, str):
        match = re.fullmatch(r"([A-Ga-g])([b#]?)(-1|[0-9])", value)
        if not match:
            raise ValueError("Expected a note name like F#2 or an integer pitch")
        letter, accidental, octave = match.groups()
        semitone = {"C": 0, "D": 2, "E": 4, "F": 5, "G": 7, "A": 9, "B": 11}
        value = (int(octave) + 1) * 12 + semitone[letter.upper()]
        value += {"b": -1, "": 0, "#": 1}[accidental]
    if type(value) is not int or not 0 <= value <= 127:
        raise ValueError("Pitch outside MIDI range")
    return value


@dataclass(frozen=True)
class Note:
    start: float | str
    end: float | str
    pitch: int | str
    velocity: int = 100
    channel: int = 1

    def fields(self):
        return self.start, self.end, midi_pitch(self.pitch), self.velocity, self.channel


class Project:
    """Pin reads and edits to one snapshot. Never refresh or retry implicitly."""

    def __init__(self, snapshot):
        self.project_id = snapshot["project_id"]
        self.revision = snapshot["revision"]

    def read(self, command, *args):
        if command not in READ_ARGS and command != "timeline":
            raise ValueError("Expected a project inspection command")
        result = request(command, *args, project_id=self.project_id)
        if (type(result.get("revision")) is not int or result["revision"] != self.revision
                or result.get("project_id") != self.project_id):
            raise BridgeError("Project changed. Inspect the new snapshot.")
        return result

    def rows(self, command, *args):
        """Collect pages without combining rows from different revisions."""
        keys = {"installed_fx": "plugins", "fx_params": "params", "midi_notes": "notes"}
        if command not in keys or len(args) != len(READ_ARGS[command]):
            raise ValueError("Expected a paged command without an offset")
        offset, rows = 0, []
        while True:
            result = self.read(command, *args, offset)
            page = result.get(keys[command])
            if not isinstance(page, list):
                raise BridgeError("Invalid page")
            rows.extend(page)
            if result.get("truncated"):
                raise BridgeError("Plugin catalog exceeds bridge limit")
            if "next_offset" not in result:
                return rows
            if (type(result["next_offset"]) is not int or not page
                    or result["next_offset"] != len(rows)):
                raise BridgeError("Invalid page offset")
            offset = result["next_offset"]

    def edit(self, command, *args, timeout=4.0):
        if command not in EDIT_ARGS:
            raise ValueError("Expected an edit command")
        result = request(command, *args, project_id=self.project_id,
                         revision=self.revision, timeout=timeout)
        if type(result.get("revision")) is not int or result["revision"] < 0:
            raise BridgeError("Invalid edit revision. Inspect the project.")
        self.revision = result["revision"]
        return result

    def insert_notes(self, clip, notes):
        fields = [field for note in notes for field in note.fields()]
        return self.edit("insert_notes", clip["item_guid"], clip["take_guid"], *fields)

    def set_notes(self, clip, updates):
        """Map indices from a fresh midi_notes snapshot to replacement Notes."""
        fields = [field for i, note in updates.items() for field in (i, *note.fields())]
        return self.edit("set_notes", clip["item_guid"], clip["take_guid"], *fields)

    def delete_notes(self, clip, indices):
        return self.edit("delete_notes", clip["item_guid"], clip["take_guid"], *indices)

    def set_fx_params(self, track, fx, values):
        return self.edit("set_fx_params", track, fx, *[v for pair in values.items() for v in pair])
