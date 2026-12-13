"""Encode edits separately from read-only inspection and transport."""
import re
from decimal import Decimal
from pathlib import PureWindowsPath
from uuid import UUID


def _text(value):
    if not isinstance(value, str) or not value.strip() or "\0" in value:
        raise ValueError("Expected nonempty text without NUL")
    return "x" + value.encode("utf-8").hex()


def _name(value):
    result = _text(value)
    if len(result) > 511 or re.search(r"[\x00-\x1f\x7f]", value):
        raise ValueError("Use a single-line name up to 255 UTF-8 bytes")
    return result


def _guid(value):
    text = str(value)
    if text.startswith("{") and text.endswith("}"):
        text = text[1:-1]
    guid = UUID(text)
    if text.lower() not in (guid.hex, str(guid)):
        raise ValueError("Invalid GUID")
    return guid.hex


def _position(value):
    text = format(Decimal(str(value)), "f") if isinstance(value, float) else str(value)
    if not re.fullmatch(r"(?:[1-9][0-9]*:)?[0-9]+(?:\.[0-9]+)?", text):
        raise ValueError("Expected seconds or BAR:BEAT")
    if ":" in text:
        bar, beat = text.split(":")
        if int(bar) > 1_000_000 or not 1 <= float(beat) <= 1024:
            raise ValueError("Invalid bar or beat")
    elif float(text) > 31536000:
        raise ValueError("Invalid seconds")
    return text


def _path(value):
    path = PureWindowsPath(value)
    if ":" in str(path)[2:] or not path.is_absolute() or not re.fullmatch("[a-zA-Z]:", path.drive):
        raise ValueError("Use an absolute local Windows path")
    if path.suffix.lower() not in {".wav", ".mp3", ".flac", ".aif", ".aiff", ".ogg"}:
        raise ValueError("Unsupported audio extension")
    return _text(str(path))


def _id(value):
    if not isinstance(value, str) or not re.fullmatch("[0-9a-f]{32}", value):
        raise ValueError("Expected a bridge edit ID")
    return value


def _integer(low, high):
    def convert(value):
        s = str(value)
        if not re.fullmatch(r"[0-9]{1,9}", s) or not low <= int(s) <= high:
            raise ValueError(f"Expected integer between {low} and {high}")
        return str(int(s))
    return convert


def _normalized(value):
    s = str(value)
    if isinstance(value, float) and 0 <= value <= 1:
        s = format(Decimal(s), "f")
    if not re.fullmatch(r"(?:0(?:\.[0-9]+)?|1(?:\.0+)?)", s):
        raise ValueError("Expected normalized value from 0 to 1")
    return s


def _switch(value):
    if value not in ("on", "off"):
        raise ValueError("Expected on or off")
    return value


_index = _integer(0, 999999)
_note = (_position, _position, _integer(0, 127), _integer(1, 127), _integer(1, 16))

# Each batch has a fixed prefix, a repeated record and a maximum count.
BATCHES = {
    "lyrics": ((_guid,), (_position, _position, _text), 128),
    "set_fx_params": ((_guid, _guid), (_index, _normalized), 128),
    "add_fx_curve": ((_guid, _guid, _index), (_position, _normalized), 256),
    "insert_notes": ((_guid, _guid), _note, 256),
    "set_notes": ((_guid, _guid), (_index, *_note), 256),
    "delete_notes": ((_guid, _guid), (_index,), 256),
}

READ_ARGS = {
    "installed_fx": (),
    "track_fx": (_guid,),
    "track_mix": (_guid,),
    "fx_points": (_guid, _guid, _index),
    "fx_params": (_guid, _guid),
    "midi_notes": (_guid,),
}


def encode_read(command, args, project_id):
    schema = READ_ARGS[command]
    if command in ("installed_fx", "fx_params", "midi_notes") and len(args) == len(schema) + 1:
        schema += (_index,)
    if len(args) != len(schema):
        raise ValueError(f"Wrong number of arguments for {command}")
    fields = [convert(value) for convert, value in zip(schema, args, strict=True)]
    return "v2", " ".join([command, project_id, *fields])


EDIT_ARGS = {
    "add_track": (_name,),
    "rename_track": (_guid, _name),
    "import_audio": (_guid, _position, _path),
    "add_fx": (_guid, _name),
    "enable_fx": (_guid, _guid, _switch),
    "remove_fx": (_guid, _guid),
    "move_fx": (_guid, _guid, _index),
    "set_mix": (_guid, _normalized, _normalized),
    "add_send": (_guid, _guid, _normalized),
    "send_gain": (_guid, _guid, _normalized),
    "remove_send": (_guid, _guid),
    "fx_preset": (_guid, _guid, _name),
    "create_midi": (_guid, _position, _position),
    **{op: prefix + record for op, (prefix, record, _) in BATCHES.items()},
    "move": (_guid, _position),
    "trim": (_guid, _position, _position),
    "split": (_guid, _position),
    "undo": (_id,),
}


def encode_edit(command, args, project_id, revision):
    if type(revision) is not int or revision < 0:
        raise ValueError("Pass the revision returned by status or timeline")
    schema = EDIT_ARGS[command]
    if command == "move" and len(args) == 3:
        schema += (_guid,)
    if command in BATCHES:
        prefix, record, limit = BATCHES[command]
        count, extra = divmod(len(args) - len(prefix), len(record))
        if extra or not 1 <= count <= limit:
            raise ValueError(f"Expected 1-{limit} complete records for {command}")
        schema = prefix + record * count
    if len(args) != len(schema):
        raise ValueError(f"Wrong number of arguments for {command}")
    fields = [convert(value) for convert, value in zip(schema, args, strict=True)]
    if command in ("set_fx_params", "set_notes", "delete_notes"):
        indices = fields[len(prefix)::len(record)]
        if len(set(indices)) != len(indices):
            raise ValueError("Duplicate index")
    return "v3", " ".join(["edit", project_id, str(revision), command, *fields])
