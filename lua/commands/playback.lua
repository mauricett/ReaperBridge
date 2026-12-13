-- Seconds, or one-based bar:beat with a fractional beat. Resolve at dispatch.
local function position(p, text)
  local bar, beat = text:match("^(%d+):(%d+%.?%d*)$")
  if bar then
    bar, beat = tonumber(bar), tonumber(beat)
    assert(bar >= 1 and bar <= 1000000 and beat >= 1 and beat <= 1024,
           "Invalid bar or beat")
    local t = reaper.TimeMap2_beatsToTime(p, beat - 1, bar - 1)
    local next_bar = reaper.TimeMap2_beatsToTime(p, 0, bar)
    assert(t >= 0 and t < next_bar, "Beat outside bar")
    return t
  end
  local t = text:match("^%d+%.?%d*$") and tonumber(text)
  assert(t and t >= 0 and t <= 31536000, "Invalid seconds")
  return t
end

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
  play = function(p, flags)
    if flags & 1 == 0 or flags & 2 ~= 0 then reaper.OnPlayButtonEx(p) end
  end,
  pause = function(p, flags)
    if flags & 1 ~= 0 and flags & 2 == 0 then reaper.OnPauseButtonEx(p) end
  end,
  halt = function(p, flags)
    if flags ~= 0 then reaper.OnStopButtonEx(p) end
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
  local flags = reaper.GetPlayStateEx(p)
  assert(flags & 4 == 0, "Transport locked during recording")
  action(p, flags, args[2], args[3])
  return project.state(p)
end
