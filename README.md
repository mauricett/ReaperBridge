# Mika REAPER Bridge

Local timeline inspection and transport control on Windows. One running REAPER instance per checkout.
Uses REAPER's embedded Lua and standard-library Python. No server, extensions or startup hooks.

## Start and inspect

1. In REAPER, open **Actions > Show action list** (shortcut **?**), section **Main**.
2. Once per checkout, choose **New action > Load ReaScript** and select
   `lua\bridge.lua` from this checkout. If prompted to run, run it once.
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

## Timeline and playback

```powershell
$state = python -m reaper_bridge status | ConvertFrom-Json
$state | Format-List project_name, project_path, track_names, playback
$target = $state.project_id
python -m reaper_bridge timeline --project $target
```

Check the tab before using its ID. It changes after a bridge restart or an observed
change of project, master track or file path. On a mismatch, inspect again.
Transport requests are refused while the target is recording. Use playback only
when it is safe to hear the project and any automation is in a safe read mode.

```powershell
# Loop eight bars, from the start of bar 1 up to the start of bar 9.
python -m reaper_bridge loop 1:1 9:1 --project $target
python -m reaper_bridge repeat on --project $target
python -m reaper_bridge seek 1:1 --project $target
python -m reaper_bridge play --project $target
python -m reaper_bridge pause --project $target
python -m reaper_bridge halt --project $target
python -m reaper_bridge repeat off --project $target
python -m reaper_bridge loop clear --project $target
```

| Command | Behavior |
| --- | --- |
| `timeline` | Read tracks, items, notes, manual and automatic fades, takes, source paths, markers and regions. Optional target. |
| `seek POS` | Move the edit cursor and seek running playback. |
| `selection START END`, `selection clear` | Set or clear the time selection. |
| `loop START END`, `loop clear` | Set or clear loop points. REAPER can link these to the time selection. Read both ranges after changes. |
| `repeat on`, `repeat off` | Enable or disable repeat independently of setting the range. |
| `play`, `pause`, `halt` | Start or resume, pause, or stop playback. Use `status` to check asynchronous changes. |
| `stop` | Shut down the bridge. Playback can continue. |

Use decimal seconds from zero (e.g. `42.5`) or one-based `BAR:BEAT` (e.g. `3:2.5`).
Bar 1 is the first internal measure, regardless of display offsets. Lua resolves both
ends against the current tempo map before setting a range. Timeline snapshots are
limited to 2,000 combined tracks, items, takes, markers and regions to limit work on
the UI thread. Source paths and notes can contain private information.

```python
from reaper_bridge import request

state = request()
timeline = request("timeline", project_id=state["project_id"])
for track in timeline["tracks"]:
    for item in track["items"]:
        print(track["name"], item["start_seconds"], item["duration_seconds"])
```

## Protocol

Version 1 retains status and stop. Version 2 uses the same envelope with `v2`
and positional arguments after the command, separated by single spaces. Example
body after the deadline: `seek <project_id> 3:2.5`. No paths or scripts are accepted.

- `lua/bridge.lua` owns the lifecycle and allowlist. It polls about every 100 ms via
  `defer`. `lua/transport.lua` handles files. `lua/protocol.lua` validates and encodes.
  `lua/commands/` contains project, timeline and playback modules. Python entry points live in `reaper_bridge/`.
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

For the opt-in transport test, open `tests/BridgeCheck.RPP` in a new tab,
keep it active and stopped, and run `python -m tests.transport_live -v`.
This exercises actual playback, selection and looping in the silent fixture.
Close the fixture without saving. The test refuses other project paths.

Future commands belong in domain modules (items, FX, routing, envelopes, renders).
Before enabling media edits, validate the active
project and target GUIDs immediately before changing anything, group edits in named
project undo blocks, and test in a disposable project. Keep analysis in Python and
use bounded work per tick. No arbitrary code dispatch.
