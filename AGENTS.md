# ReaperBridge working guide

Windows tooling for collaborative music production in a running REAPER session.
Keep songs, personal paths, media and runtime files out of this public repo.

## Start small

Run `git status -sb` at the repo root. Pick the matching row and read only the
relevant function and test. Consult individual README sections for usage or
protocol details. Skip full source dumps and history unless needed.

| Task | Entry points | Tests |
| --- | --- | --- |
| Python API and CLI | reaper_bridge/{client,commands,__main__}.py | tests/test_{client,commands}.py |
| Dispatch and files | lua/{bridge,protocol,transport}.lua | tests/live.py, tests/safety_offline.lua |
| Inspect or play | lua/commands/{project,timeline,playback}.lua, lua/position.lua | tests/transport_live.py |
| Edit or undo | reaper_bridge/edits.py, lua/commands/{edits,tracks,items}.lua | tests/test_edits.py, tests/edits_live.py |
| MIDI, FX, automation or mix | reaper_bridge/{music,edits}.py, lua/commands/{midi,fx,mixer}.lua | tests/test_music.py, tests/music_offline.lua, tests/edits_live.py |

## Live sessions

- Start with `python -m reaper_bridge status`. One instance, multiple tabs.
  Filter timeline results in Python to relevant fields. Paths and lyrics can be private.
- Check project ID before transport and edits. Edits require stopped playback,
  current revision and applicable target GUIDs. Validate batches before opening
  named undo blocks. Preserve source media. After a mismatch or timeout, inspect
  before acting again. A submitted edit may already have run.
- Lua stays loaded across tabs. After Lua changes, coordinate with the user to
  stop the bridge and rerun the existing action once. CLI `stop` exits the
  bridge. `halt` stops playback. Python-only changes need no Lua restart.
- `python -m unittest -v` runs Python, CLI, matrix checks and Lua simulations
  (skipped without Neovim). Maintain `tests/COVERAGE.md` when changing commands.
- Use only a fresh stopped `tests/BridgeCheck.RPP` tab for live work.
  `python -m unittest -fv tests.live tests.transport_live tests.edits_live`
  checks transport and timeline restoration. See README for the optional
  native rollback and MIDI test. Close the fixture without saving.

## Design and direction

Python handles orchestration and analysis. Embedded Lua polls files via
`defer`. Keep callbacks short, allowlist commands and validate again in Lua.

Music commands use snapshot indices for notes/parameters and GUIDs for objects.
Refresh indices after edits. Lua simulations supplement live checks (see README).
Live FX tests use stock ReaSynth and ReaEQ. Candidates
include excerpt rendering, duplication and crossfades. Keep this guide short.
