import argparse
import json
import sys

from .client import BridgeError, request
from .commands import COMMANDS


def main():
    parser = argparse.ArgumentParser(
        description="Inspect, play or edit REAPER timelines in an identified project.",
        epilog="Use seconds or BAR:BEAT. seek takes one position. selection and "
               "loop take START END or clear. repeat takes on/off. "
               "halt stops playback. stop exits the bridge.")
    parser.add_argument("command", choices=COMMANDS, default="status", nargs="?")
    parser.add_argument("values", nargs="*")
    parser.add_argument("--project", help="project_id from status, required except status/timeline/stop")
    parser.add_argument("--revision", type=int, help="revision from status or timeline for edits")
    parser.add_argument("--timeout", type=float, default=4.0)
    args = parser.parse_intermixed_args()
    try:
        result = request(args.command, *args.values, project_id=args.project,
                         revision=args.revision, timeout=args.timeout)
    except (BridgeError, OSError, ValueError) as exc:
        parser.exit(1, f"Bridge: {exc}\n")
    sys.stdout.reconfigure(encoding="utf-8")
    print(json.dumps(result, indent=2, ensure_ascii=False))


if __name__ == "__main__":
    main()
