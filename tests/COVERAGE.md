# ReaperBridge coverage

Each row names at least one test method. The offline matrix check compares
these commands with the Python registry and resolves the test names through
unittest. A row is a review aid. It cannot tell whether an assertion is strong
enough or an optional test ran on a given machine.

**Live** means tests.live, tests.transport_live or tests.edits_live on the
silent BridgeCheck tab. **Host** means the optional tests.host_live one-shot
ReaScript. **Lua** means a real Lua module with simulated REAPER calls.
**Python** includes a subprocess CLI with a temporary mailbox.

| Commands | Tests | Evidence and limits |
| --- | --- | --- |
| `status` | `test_concurrent`, `test_examples`, `test_safety` | Live parallel readers, Python default CLI, Lua tab, path, master and session changes. No live tab switching. |
| `timeline` | `test_timeline`, `test_safety` | Live markers, regions, notes, take metadata, fades. Empty and over-limit snapshots in Lua. |
| `seek`, `selection`, `loop`, `repeat` | `test_transport`, `test_guardrails`, `test_native_undo_and_midi` | Live seconds, fractional beats, running seek, loop wrap, clear and restore. Host checks 120 BPM 4/4 to 60 BPM 3/4. No tempo ramps. |
| `play`, `pause`, `halt` | `test_transport`, `test_safety` | Live pause, resume, halt and edit refusal. Recording flags only in Lua. |
| `stop` | `test_safety`, `test_legacy` | Lua checks reply, end of polling and session removal. Regular live tests keep the bridge running. |
| `add_track`, `rename_track`, `lyrics` | `test_tracks_and_lyrics`, `test_duplicate_edit`, `test_competing_edits` | Live Unicode, late invalid line, stale revision, replay and two writers from one snapshot. |
| `undo` | `test_tracks_and_lyrics`, `test_safety`, `test_native_undo_and_midi` | Live top-only and chained undo. Host injects failure after a real gain write. Lua tests unchanged, unrelated and refused undo points, manual revisions and colliding ID prefixes. |
| `import_audio`, `move`, `trim`, `split` | `test_audio`, `test_aiff`, `test_refusals`, `test_safety` | Live WAV and AIFF bytes, offsets, boundaries, cross-track movement, missing file and MIDI trim refusal. Locked items simulated. No codec matrix, stretch, take envelopes or grouped moves. |
| `create_midi`, `midi_notes` | `test_midi`, `test_note_pages` | Live empty take, maximum insert batch, 257-note pagination and stale read rejection. |
| `insert_notes`, `set_notes`, `delete_notes` | `test_chord_and_crossing`, `test_note_pages`, `test_music`, `test_native_undo_and_midi` | Live boundary notes, channels, overlaps, sub-tick rejection, crossing and indexed deletes. Host verifies muted selected note and CC. Pools, loops, external MIDI, multiple takes and sort recovery simulated. |
| `installed_fx`, `add_fx`, `track_fx` | `test_fx`, `test_music` | Live catalog traversal, exact names and separate ReaSynth instances. Lua forces pagination, duplicate names, truncation, duplicate GUIDs and offline FX. |
| `fx_params`, `set_fx_params` | `test_fx`, `test_music` | Live discrete and continuous parameter batch, endpoints, invalid index and readback. Lua forces parameter pagination and second setter failure. |
| `enable_fx`, `move_fx`, `remove_fx` | `test_fx` | Live bypass, enable, move both directions, remove and undo by GUID. |
| `fx_preset` | `test_preset` | Live ReaEQ stock preset, parameter count, GUID and restoration. Optional stock content. |
| `fx_points`, `add_fx_curve` | `test_fx`, `test_music` | Live time, shape, value, duplicate time, existing envelope refusal and undo. No automation-item editing or audible evaluation. |
| `set_mix`, `track_mix` | `test_mixer`, `test_routing`, `test_safety` | Live gain and pan endpoints, Lua second setter failure. No dual pan or automation write modes. |
| `add_send`, `send_gain`, `remove_send` | `test_mixer`, `test_routing`, `test_music` | Live self, duplicate, direct and indirect feedback rejection, routing fields and unrelated sends. Folder routes and ambiguous destinations simulated. |

Additional tests cover malformed packets and responses, request sizes, expiry,
client timeouts on either side of publication, CLI errors, pitch spelling and
helper revision handling. The tests do not model crashes, arbitrary plugin
side effects, recovery from lost undo history or every REAPER preference.
