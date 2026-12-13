# Mika REAPER Bridge

Control a running REAPER session on Windows from Python or PowerShell. You can
inspect the timeline, control playback, arrange audio, write MIDI, adjust plugins
and automate their parameters, or set track levels and sends.

The bridge uses REAPER's built-in Lua and the Python 3.10+ standard library. It works
with one running REAPER instance at a time. Multiple project tabs are supported.

## First-time setup

1. In REAPER, open **Actions** and click **New action**.
2. Choose **Load ReaScript**. In the ReaperBridge folder, open the `lua` folder
   and select `bridge.lua`.
3. If the script hasn't started automatically, select **Script: bridge.lua**
   in **Actions** and click **Run** once.

## Check the connection

Open PowerShell in the ReaperBridge folder (the one containing this README) and run

```powershell
python -m reaper_bridge status
```

You should see the REAPER version, active project, tracks and cursor position.

## Stop and restart

To stop the bridge, run `python -m reaper_bridge stop` in PowerShell.

To start it again, open **Actions** in REAPER, search for `bridge.lua`, select
**Script: bridge.lua** and click **Run**. You only need to load the script once.
Restart the bridge after changing any Lua files.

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
Bar 1 is the first internal measure, regardless of display offsets. Use up to
31,536,000 seconds or bar 1,000,000. The beat must be inside the measure. Lua resolves both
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

## Editing a stopped project

Inspect the target tab first. Every edit requires its `project_id` and `revision`
from status or timeline. Pass these as `--project` and `--revision` on the CLI.
Use GUIDs from the timeline or a successful edit result for tracks and items.
A stale revision, wrong tab, running transport or invalid target fails before editing.
If the revision changes unexpectedly, inspect again and reconsider the edit.
Revision is REAPER's state change counter, not a persistent version identifier.

| Command and positional arguments | Effect |
| --- | --- |
| `add_track NAME` | Append a track without default FX. Returns `track_guid`. |
| `rename_track TRACK NAME` | Set a single-line name up to 255 UTF-8 bytes. |
| `lyrics TRACK START END TEXT [START END TEXT ...]` | Place 1–128 empty items with notes. Returns `item_guids` in input order. |
| `import_audio TRACK START PATH` | Reference a full local WAV, MP3, FLAC, AIF, AIFF or OGG by absolute Windows path. Returns `item_guid` and duration. |
| `move ITEM START [TRACK]` | Move an individual unlocked item, optionally to another track. |
| `trim ITEM START END` | Shorten inside the original bounds. Accepts notes and single-take, non-looped audio without stretch markers or take envelopes. |
| `split ITEM POS` | Split inside the item. Returns `left_guid` and `right_guid`. |
| `undo EDIT_ID` | Undo only if this session's matching edit is still on top of the project's undo stack. |

Positions are absolute seconds or BAR:BEAT. These are direct item edits. They do
not ripple other clips or move grouped items together. Keep source files available.
REAPER may create peak caches. The bridge never saves the project or rewrites media.

Example for the disposable test tab, after checking the project and stopping playback:

```python
from pathlib import Path
from reaper_bridge import request

s = request()
if Path(s["project_path"]) != Path("tests/BridgeCheck.RPP").resolve():
    raise RuntimeError("Open the disposable test tab first")
target = s["project_id"]
track = request("add_track", "Words", project_id=target, revision=s["revision"])
batch = request("lyrics", track["track_guid"],
                "1:1", "1:2", "Left foot.", "1:2", "1:3", "Right foot.",
                project_id=target, revision=track["revision"])
request("undo", batch["edit_id"], project_id=target, revision=batch["revision"])
```

Each edit creates a named undo block. The example undoes both lines together
and leaves the new track. Keep REAPER undo history enabled. A successful edit
reports `undo_available` when REAPER exposed a new matching undo point. Undo
checks the full request ID in the label, the project token and the revision at
the head of an uninterrupted chain of bridge edits. An intervening manual change
can invalidate that chain even if the same undo label is still visible. A new
snapshot alone cannot restore it.

If a setter fails, Lua attempts one rollback only when the matching label is
new and on top. An “undone” error means REAPER accepted that undo. It does
not prove every plugin or external effect was restored. There is no atomicity
guarantee. Inspect affected tracks, clips or controls after errors and
timeouts. Work on a versioned copy of valuable projects, keep a separate
backup and avoid simultaneous edits. REAPER's change counter cannot detect
every change inside a plugin or an unobserved switch away and back.

## MIDI, instruments and mixing

If you updated the Lua files, [restart the bridge](#stop-and-restart) and check
`status` again before using the new commands.

### Try a one-bar bassline

Open `tests/BridgeCheck.RPP` in a new tab and leave playback stopped. Run this
Python example from the repository root. It adds a track with REAPER's stock
ReaSynth instrument and four notes, then reads the notes back. It leaves the
edits in place without playing or saving. Close the test tab without saving
when you're done.

```python
from pathlib import Path
from reaper_bridge import request
from reaper_bridge.music import Note, Project

state = request()
if Path(state["project_path"]) != Path("tests/BridgeCheck.RPP").resolve():
    raise RuntimeError("Open the disposable test tab first")
project = Project(state)
matches = [fx["name"] for fx in project.rows("installed_fx")
           if fx["name"].startswith("VSTi: ReaSynth (Cockos)")]
if len(matches) != 1:
    raise RuntimeError("Expected one stock ReaSynth entry in REAPER's FX browser")
track = project.edit("add_track", "Bass")["track_guid"]
project.edit("set_mix", track, 0.2, 0.5)
fx = project.edit("add_fx", track, matches[0], timeout=15)["fx_guid"]
params = project.rows("fx_params", track, fx)
print([(p["index"], p["name"], p.get("display")) for p in params])
clip = project.edit("create_midi", track, "1:1", "2:1")
project.insert_notes(clip, [
    Note("1:1", "1:1.5", "F#2", 110),
    Note("1:1.5", "1:2", "F#2", 85),
    Note("1:2", "1:3", "A2"),
    Note("1:3", "2:1", "E2"),
])
notes = project.rows("midi_notes", clip["item_guid"])
print([(n["index"], n["pitch"], n["velocity"]) for n in notes])
```

`Project` pins the inspected project and revision. Each successful edit advances
its revision. After a manual edit, inspect the project again and create a new
`Project` from that snapshot.

### Plugin compatibility

`installed_fx` reads REAPER's catalog without loading plugins. A listed plugin
can still fail to load or require activation or missing samples. The bridge
uses the parameters and presets each plugin exposes to REAPER. Controls found
only in a plugin's own interface still require manual interaction.

Load only trusted plugins. Some take time to start or open a dialog. If a
request times out, inspect `track_fx` and check REAPER for dialogs before
trying again. The plugin may already be on the track.

### Reading the project

These commands require `--project` without `--revision`. Python's
`project.read(command, *args)` checks the revision. For paged commands,
`project.rows(command, *args)` collects all pages without an offset argument.
All indices and offsets below start at zero. Use GUIDs to address objects.

| Command | Result |
| --- | --- |
| `installed_fx [OFFSET]` | Up to 128 `plugins` with exact names and identifiers. Catalog limit 16,384. |
| `track_fx TRACK` | Ordered `effects` with FX GUIDs, enabled/offline flags, parameter counts and preset names where available. |
| `fx_params TRACK FX [OFFSET]` | Up to 128 `params` with indices, names, identifiers, normalized values and display strings where available. |
| `fx_points TRACK FX PARAM` | Base envelope points (up to 2,048) and automation item count. |
| `midi_notes ITEM [OFFSET]` | Up to 256 source `notes` from the active take with tick positions, seconds, channels, velocities, selection and mute states. Loops are not expanded. |
| `track_mix TRACK` | Linear gain, normalized pan, mute and main send state, and outgoing track sends. |

Use the returned `next_offset` when present. Refresh note indices after each
edit since sorting can change them. The timeline marks MIDI takes with `is_midi`.

### Editing music

All commands below use the stopped-project edit rules above. TRACK, ITEM, TAKE,
FX and DEST are GUIDs. Positions are absolute seconds or one-based BAR:BEAT.

| Command | Effect |
| --- | --- |
| `create_midi TRACK START END` | Make a non-looping clip and return `item_guid` and `take_guid`. |
| `insert_notes ITEM TAKE NOTE ...` | Insert 1-256 notes in one undo block. |
| `set_notes ITEM TAKE INDEX NOTE ...` | Update 1-256 distinct notes, preserving selection and mute. |
| `delete_notes ITEM TAKE INDEX ...` | Delete 1-256 distinct notes by snapshot index. |
| `add_fx TRACK NAME` | Append one plugin by unique, exact catalog name and return `fx_guid`. |
| `move_fx TRACK FX INDEX` | Move an instance within the chain. |
| `enable_fx TRACK FX on/off` | Enable or bypass an instance. |
| `remove_fx TRACK FX` | Delete an instance. |
| `fx_preset TRACK FX NAME` | Load a preset exposed to REAPER. |
| `set_fx_params TRACK FX INDEX VALUE ...` | Set up to 128 distinct normalized values (0-1). Returns actual parameter readings. |
| `add_fx_curve TRACK FX PARAM TIME VALUE ...` | Create a linear envelope with 1-256 strictly increasing points. Refuses existing envelopes. |
| `set_mix TRACK GAIN PAN` | Set linear gain from 0 to 1 (unity) and pan from 0 (left) to 1 (right), centered at 0.5. |
| `add_send TRACK DEST GAIN` | Create a post-fader stereo audio send on channels 1/2 with MIDI disabled. |
| `send_gain TRACK DEST GAIN` | Set an existing send's linear gain (0-1). |
| `remove_send TRACK DEST` | Remove the unique send to the destination. |

Each NOTE expands to `START END PITCH VELOCITY CHANNEL`. Pitch is 0-127,
velocity 1-127, channel 1-16. Python `Note` also accepts scientific pitch names
(C4 = 60). Use `project.set_notes(clip, {0: Note("1:1", "1:2", "G2")})`
or `project.delete_notes(clip, [0])` after inspecting the current indices.
Note edits require one unlocked, non-looped, unpooled in-project MIDI take
with at most 8,192 notes before and after the edit. The bridge checks MIDI pools
by reading item state (up to 2,000 project items and 8 MiB of scanned chunks).
It refuses edits if it cannot verify isolation. Insertions and replacements
must fit the clip, span at least one tick after rounding and avoid same-channel,
same-pitch overlaps. The bridge checks the resulting note list, including
selection and mute, after sorting. It does not compare the entire MIDI stream.

FX commands address online, top-level instances in ordinary track chains.
Use `project.set_fx_params(track, fx, {index: value})` with indices from the
current parameter list. A normalized value of 0.5 can mean different things
across plugins. Check the returned display value. Adding FX
requires the full catalog to fit the limit so duplicate names can be ruled out.
A plugin may quantize the requested value. Existing automation may
override manual settings. Send edits require an unambiguous destination.
New sends leave the original main output enabled. The bridge checks sends
and parent routes for feedback before adding a send or changing its gain.

## Protocol

Version 1 retains status and stop. Version 2 uses the same envelope with `v2`
and positional arguments after the command, separated by single spaces. Example
body after the deadline: `seek <project_id> 3:2.5`.
Version 3 uses `v3 <expiry> edit <project_id> <revision> <operation> <args...>`
after the request UUID. GUIDs are compact lowercase hex. Names, paths and notes
are UTF-8 encoded as hex with an x prefix. No arbitrary code dispatch.

- `lua/bridge.lua` owns the lifecycle and allowlist. It polls about every 100 ms via
  `defer`. `lua/transport.lua` handles files. `lua/protocol.lua` validates and encodes.
  `lua/commands/` contains inspection, playback and edit modules. Python entry points live in `reaper_bridge/`.
- `runtime/active` contains a fresh 32-digit lowercase hex session GUID.
  Clients publish ASCII `<uuidhex> v1 <expiry_unix_seconds> <command>` without newline
  into `<session>.req` via a same-directory rename. Windows refuses to overwrite a
  pending request. Other callers wait up to the timeout. No FIFO guarantee.
- Lua removes the request before dispatch, checks expiry and remembers executed IDs
  until shutdown. An unread original reply takes precedence over a
  duplicate. The v1/v2 limit is 256 bytes. Missing usable IDs and requests
  over 32 KiB (the v3 limit) are dropped.
  It publishes UTF-8 JSON in `<session>.<uuidhex>.json` by rename. Python checks
  both identifiers and reads either `result` or `error`, then removes the reply.
  Empty Lua tables encode as arrays. Only use dense arrays or string-keyed records.
- Four-second default timeout (`--timeout`). The client uses a monotonic clock.
  Lua expiry rounds up to whole seconds. A timeout after publication leaves the
  outcome unknown. Never retry a write blindly. Late responses can remain on disk.
  The next session ignores all old requests. Runtime files are trusted local IPC,
  so keep this directory private and outside cloud sync.

## Tests

Run from the repository root on Windows. The [coverage matrix](tests/COVERAGE.md)
maps commands to assertions and lists simulated cases and gaps. No live test
runs during default discovery.

### Offline

```powershell
python -m unittest -v
```

Includes CLI subprocesses with isolated mailboxes. If Neovim with Lua script
support (`-l`) is on PATH, discovery also runs two Lua simulations in temporary
copies. Otherwise unittest reports two skips. Run just those simulations with
`python -m unittest -v tests.test_lua`. No standalone Lua installation is needed.

### Live REAPER

Use a fresh, stopped `tests/BridgeCheck.RPP` in a new tab, with the current
bridge running, undo enabled and no other clients. Keep the fixture active and
leave REAPER alone until the run ends. Only use a setup where silent playback
is safe. Tested on REAPER 7.86 for Windows.

```powershell
python -m unittest -fv tests.live tests.transport_live tests.edits_live
```

Run individual modules with `python -m tests.edits_live -v` or substitute
`tests.live` (protocol and concurrency) or `tests.transport_live` (silent
playback and timeline). The combined command stops on the first failure.
Playback and edit tests check the fixture path, stopped state and expected
silent contents. They compare timeline and transport after cleanup. The edit
suite walks back confirmed undo IDs. Optional FX cases require stock VSTi
ReaSynth and VST ReaEQ with the stock Basic 11 band preset. Missing stock
content can cause skips. No third-party plugin is required.

For an additional host check, set `REAPER_EXE` to the full executable path
of the running installation in your PowerShell session, then run

```powershell
python -m tests.host_live -v
```

This invokes a one-shot ReaScript in that instance. It requires a short-lived
test request, the fixture path and a matching revision. It creates a temporary
tempo and meter change, checks selected and muted notes alongside a CC event,
and injects a failure after writing track gain to check real rollback. Its
test operations are local to the script. It skips if `REAPER_EXE` is unset.

The suites leave the bridge running. Undo can leave the tab marked modified
and populate redo history. Silent WAV and AIFF files stay in ignored `runtime/`
for redo. Close the fixture **without saving** before removing them. If a
cleanup check fails or an edit times out, inspect first and reopen a fresh
fixture before rerunning. Never compensate with a blind undo.
