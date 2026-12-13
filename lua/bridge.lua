-- @description Mika REAPER Bridge (read only)
local here = debug.getinfo(1, "S").source:sub(2):match("^(.*[/\\])")
local protocol = dofile(here .. "protocol.lua")
local commands = {
  status = dofile(here .. "commands/project.lua"),
  stop = function() return {stopped=true} end
}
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
