"""Encode edits separately from read-only inspection and transport."""
import re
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
    return UUID(str(value)).hex


def _position(value):
    text = str(value)
    if not re.fullmatch(r"(?:[1-9][0-9]*:)?[0-9]+(?:\.[0-9]+)?", text):
        raise ValueError("Expected seconds or BAR:BEAT")
    return text


def _path(value):
    path = PureWindowsPath(value)
    if not path.is_absolute() or not re.fullmatch("[a-zA-Z]:", path.drive):
        raise ValueError("Use an absolute local Windows path")
    if path.suffix.lower() not in {".wav", ".mp3", ".flac", ".aif", ".aiff", ".ogg"}:
        raise ValueError("Unsupported audio extension")
    return _text(str(path))


def _id(value):
    if not isinstance(value, str) or not re.fullmatch("[0-9a-f]{32}", value):
        raise ValueError("Expected a bridge edit ID")
    return value


# Each tuple is one allowed argument list. Lyrics expand to repeated triples.
EDIT_ARGS = {
    "add_track": (_name,),
    "rename_track": (_guid, _name),
    "import_audio": (_guid, _position, _path),
    "lyrics": (_guid, _position, _position, _text),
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
    if command == "lyrics":
        if not 4 <= len(args) <= 385:
            raise ValueError("Expected track and 1-128 lyric triples")
        schema = (_guid,) + schema[1:] * ((len(args) - 1) // 3)
    if len(args) != len(schema):
        raise ValueError(f"Wrong number of arguments for {command}")
    fields = [convert(value) for convert, value in zip(schema, args, strict=True)]
    return "v3", " ".join(["edit", project_id, str(revision), command, *fields])
