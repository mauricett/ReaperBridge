"""Windows client. A single atomic, no-overwrite rename queues a command."""
import json
import math
from pathlib import Path
import re
import time
from uuid import uuid4

from .commands import encode_command

RUNTIME = Path(__file__).resolve().parents[1] / "runtime"


class BridgeError(RuntimeError):
    pass


def _session(root):
    try:
        session = (root / "active").read_text(encoding="ascii")
    except FileNotFoundError:
        raise BridgeError("Bridge offline. Run lua/bridge.lua in REAPER.") from None
    except UnicodeError as exc:
        raise BridgeError("Invalid bridge session") from exc
    if not re.fullmatch("[0-9a-f]{32}", session):
        raise BridgeError("Invalid bridge session")
    return session


def _record(pairs):
    record = dict(pairs)
    if len(record) != len(pairs):
        raise ValueError("Duplicate response key")
    return record


def _finite(text):
    number = float(text)
    if not math.isfinite(number):
        raise ValueError("Non-finite response number")
    return number


def _decode(data, session, rid):
    try:
        reply = json.loads(data, object_pairs_hook=_record, parse_float=_finite, parse_constant=_finite)
    except (ValueError, RecursionError) as exc:
        raise BridgeError("Malformed reply") from exc
    if not isinstance(reply, dict) or reply.get("session") != session or reply.get("id") != rid:
        raise BridgeError("Reply session or ID mismatch")
    if "error" in reply:
        if "result" in reply or not isinstance(reply["error"], str) or not reply["error"]:
            raise BridgeError("Malformed reply")
        raise BridgeError(reply["error"])
    if not isinstance(reply.get("result"), dict):
        raise BridgeError("Missing result")
    return reply["result"]


def request(command="status", *args, project_id=None, revision=None, timeout=4.0, runtime=RUNTIME):
    version, body = encode_command(command, args, project_id, revision)
    if not math.isfinite(timeout) or timeout <= 0:
        raise ValueError("Timeout must be finite and positive")
    session = _session(runtime)
    rid = uuid4().hex
    inbox = runtime / f"{session}.req"
    tmp = runtime / f"{session}.{rid}.tmp"
    reply = tmp.with_suffix(".json")
    end = time.monotonic() + timeout
    expires = math.ceil(time.time() + timeout)
    queued = False
    try:
        payload = f"{rid} {version} {expires} {body}".encode("ascii")
        limit = 32768 if version == "v3" else 256
        if len(payload) > limit:
            raise ValueError(f"Request exceeds {limit} bytes")
        tmp.write_bytes(payload)
        while time.monotonic() < end:
            if not queued:
                if _session(runtime) != session:
                    raise BridgeError("Session changed before submission")
                try:
                    tmp.rename(inbox)  # On Windows, fails if another caller owns it.
                except FileExistsError:
                    time.sleep(0.02)
                    continue
                queued = True
            try:
                data = reply.read_bytes()
            except FileNotFoundError:
                time.sleep(0.02)
                continue
            reply.unlink(missing_ok=True)
            return _decode(data, session, rid)
        detail = "outcome unknown, check REAPER" if queued else "mailbox busy, not submitted"
        raise BridgeError(f"Timeout ({rid}): {detail}")
    finally:
        tmp.unlink(missing_ok=True)
