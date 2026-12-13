# Mika REAPER Bridge

Local, read-only project inspection on Windows. One running REAPER instance per checkout.
Uses REAPER's embedded Lua and standard-library Python. No server, extensions or startup hooks.

## Start and inspect

1. In REAPER, open **Actions → Show action list** (shortcut **?**), section **Main**.
2. Once per checkout, choose **New action → Load ReaScript** and select
   `D:\Projects\Tools\ReaperBridge\lua\bridge.lua`. If prompted to run, run it once.
3. On subsequent starts, find **Script: bridge.lua** in Actions and run it once.
   Restart the script after editing Lua modules.

From PowerShell in this repository:

```powershell
python -m reaper_bridge status
python -c "from reaper_bridge import request; print(request()['edit_cursor_seconds'])"
python -m reaper_bridge stop
```

`stop` exits the script only. Closing REAPER also stops it. A crash may leave an old
session file. Running the action again publishes a fresh session. With the script
stopped and clients closed, the entire ignored `runtime/` directory is disposable.

## What status means

One snapshot of the active project tab. The path is the project file, empty for an
unsaved tab. Names follow REAPER's display conventions (including Track N). Tracks
exclude the master. Seconds are relative to project start. BPM is the tempo map at
the **edit cursor**, independent of the moving playhead. Transport flags can coexist
(1 playing, 2 paused, 4 recording). Zero means stopped.

## Protocol v1

- `lua/bridge.lua` owns the lifecycle and allowlist. It polls about every 100 ms via
  `defer`. `lua/transport.lua` handles files. `lua/protocol.lua` validates and encodes.
  `lua/commands/project.lua` reads REAPER. Python entry points live in `reaper_bridge/`.
- `runtime/active` contains a fresh 32-digit lowercase hex session GUID.
  Clients publish ASCII `<uuidhex> v1 <expiry_unix_seconds> <command>` without newline
  into `<session>.req` via a same-directory rename. Windows refuses to overwrite a
  pending request. Other callers wait up to the timeout. No FIFO guarantee.
- Lua removes the request before dispatch, checks expiry and remembers executed IDs
  until shutdown. Requests without a usable ID or over 256 bytes are dropped.
  It publishes UTF-8 JSON in `<session>.<uuidhex>.json` by rename. Python checks
  both identifiers and reads either `result` or `error`, then removes the reply.
  Empty Lua tables encode as arrays. Only use dense arrays or string-keyed records.
- Four-second default timeout (`--timeout`). The client uses a monotonic clock.
  Lua expiry rounds up to whole seconds. A timeout after publication leaves the
  outcome unknown. Never retry a write blindly. Late responses can remain on disk.
  The next session ignores all old requests. Runtime files are trusted local IPC,
  so keep this directory private and outside cloud sync.

## Tests and extension points

```powershell
python -m unittest -v
python -m tests.live -v   # requires a running bridge and no other clients
```

For the manual check, take a snapshot, move the edit cursor in REAPER, then ask for
another snapshot without revealing where you clicked.

Future commands belong in domain modules (items, FX, routing, envelopes, renders).
Before enabling edits, introduce versioned typed arguments, validate the active
project and target GUIDs immediately before changing anything, group edits in named
project undo blocks, and test in a disposable project. Keep analysis in Python and
use bounded work per tick. No arbitrary code dispatch.
