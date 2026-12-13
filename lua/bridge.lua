-- @description Mika REAPER Bridge (timeline, playback and edits)
local here = debug.getinfo(1, "S").source:sub(2):match("^(.*[/\\])")
local protocol = dofile(here .. "protocol.lua")
local project = dofile(here .. "commands/project.lua")
local timeline = dofile(here .. "commands/timeline.lua")
local position = dofile(here .. "position.lua")
local playback = assert(loadfile(here .. "commands/playback.lua"))(position)
local edits = dofile(here .. "commands/edits.lua")
local items = dofile(here .. "commands/items.lua")
local tracks = dofile(here .. "commands/tracks.lua")
local fx = dofile(here .. "commands/fx.lua")
local midi = dofile(here .. "commands/midi.lua")
local mixer = dofile(here .. "commands/mixer.lua")
local edit, reads = edits(project, position, tracks, items, fx, midi, mixer)
local commands = {
  edit = edit,
  status = function(args)
    assert(#args == 0, "Unexpected arguments")
    return project.status()
  end,
  timeline = function(args)
    assert(#args <= 1, "Expected optional project ID")
    return timeline(project, args[1])
  end,
  stop = function(args)
    assert(#args == 0, "Unexpected arguments")
    return {stopped=true}
  end
}
for command, read in pairs(reads) do commands[command] = read end
for _, command in ipairs({"play", "pause", "halt", "seek", "selection", "loop", "repeat"}) do
  commands[command] = function(args) return playback(project, command, args) end
end
local session = reaper.genGuid():gsub("[^%x]", ""):lower()
assert(#session == 32)
local io_bridge = dofile(here .. "transport.lua")(here .. "../runtime/", session)
local seen = {}
local next_poll, next_check = 0, 0

local function tick()
  local now = reaper.time_precise()
  if now >= next_poll then
    next_poll = now + 0.09
    if now >= next_check then
      if not io_bridge.current() then return end
      next_check = now + 1
    end
    local raw = io_bridge.receive()
    if raw then
      if not io_bridge.current() then return end
      local id, data, stop = protocol.dispatch(raw, session, commands, seen)
      if id then io_bridge.respond(id, data) end
      if stop then return end
    end
  end
  reaper.defer(tick)
end

io_bridge.start()
reaper.atexit(io_bridge.finish)
reaper.defer(tick)
