import argparse
import json
import sys

from .client import BridgeError, COMMANDS, request


def main():
    parser = argparse.ArgumentParser(description="Ask the running REAPER bridge")
    parser.add_argument("command", choices=COMMANDS, default="status", nargs="?")
    parser.add_argument("--timeout", type=float, default=4.0)
    args = parser.parse_args()
    try:
        result = request(args.command, timeout=args.timeout)
    except (BridgeError, OSError, ValueError) as exc:
        parser.exit(1, f"Bridge: {exc}\n")
    sys.stdout.reconfigure(encoding="utf-8")
    print(json.dumps(result, indent=2, ensure_ascii=False))


if __name__ == "__main__":
    main()
