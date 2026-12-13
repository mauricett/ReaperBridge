"""Build the small, positional command language. Lua validates independently."""
import re

TRANSPORT = ("play", "pause", "halt", "seek", "selection", "loop", "repeat")
COMMANDS = ("status", "timeline", *TRANSPORT, "stop")


def encode_command(command, args, project_id):
    if command not in COMMANDS:
        raise ValueError("Unsupported command")
    if command in ("status", "stop"):
        if args or project_id is not None:
            raise ValueError("No arguments expected")
        return "v1", command
    fields = [command]
    if command in TRANSPORT or project_id is not None:
        if not isinstance(project_id, str) or not re.fullmatch("[a-f0-9]{32}", project_id):
            raise ValueError("Pass the project_id returned by status")
        fields.append(project_id)

    if command == "repeat":
        if args not in (("on",), ("off",)):
            raise ValueError("Expected on or off")
    elif command in ("selection", "loop") and args == ("clear",):
        pass
    else:
        count = {"seek": 1, "selection": 2, "loop": 2}.get(command, 0)
        if len(args) != count:
            raise ValueError(f"{command} expects {count} positions")
        for value in args:
            if not re.fullmatch(r"(?:[1-9][0-9]*:)?[0-9]+(?:\.[0-9]+)?", str(value)):
                raise ValueError("Expected nonnegative seconds or BAR:BEAT")
    return "v2", " ".join([*fields, *map(str, args)])
