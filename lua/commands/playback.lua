local position = ...

local function set_range(p, loop, first, last)
  if first == "clear" and not last then
    reaper.GetSet_LoopTimeRange2(p, true, loop, 0, 0, false)
    return
  end
  assert(first and last, "Expected START END or clear")
  local a, b = position(p, first), position(p, last)
  assert(a < b, "End must follow start")
  reaper.GetSet_LoopTimeRange2(p, true, loop, a, b, false)
end

local actions = {
  play = function(p, state)
    if not state.playing or state.paused then reaper.OnPlayButtonEx(p) end
  end,
  pause = function(p, state)
    if state.playing and not state.paused then reaper.OnPauseButtonEx(p) end
  end,
  halt = function(p, state)
    if state.flags ~= 0 then reaper.OnStopButtonEx(p) end
  end,
  seek = function(p, _, target)
    reaper.SetEditCurPos2(p, position(p, target), false, true)
  end,
  selection = function(p, _, a, b) set_range(p, false, a, b) end,
  loop = function(p, _, a, b) set_range(p, true, a, b) end,
  ["repeat"] = function(p, _, value)
    assert(value == "on" or value == "off", "Expected on or off")
    reaper.GetSetRepeatEx(p, value == "on" and 1 or 0)
  end
}

return function(project, command, args)
  local action = assert(actions[command], "Unknown command")
  local range = command == "selection" or command == "loop"
  local single = command == "seek" or command == "repeat"
  local count = range and (args[2] == "clear" and 1 or 2) or (single and 1 or 0)
  assert(#args == count + 1, "Expected project ID and correct argument count")
  local p = project.active(args[1])
  local state = project.playback(p)
  assert(not state.recording, "Transport locked during recording")
  action(p, state, args[2], args[3])
  return project.state(p)
end
