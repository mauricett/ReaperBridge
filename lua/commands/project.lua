local M = {}
local last, last_path, last_master, token

-- No project writes. Invalidate the handle on observed tab, path or master changes.
function M.active(expected)
  local p, path = reaper.EnumProjects(-1, "")
  assert(p, "No active project")
  local master = reaper.GetTrackGUID(reaper.GetMasterTrack(p))
  if p ~= last or path ~= last_path or master ~= last_master then
    last, last_path, last_master = p, path, master
    token = reaper.genGuid():gsub("[^%x]", ""):lower()
  end
  assert(not expected or expected == token, "Project changed. Inspect status again.")
  return p, token, path
end

local function range(p, loop)
  local a, b = reaper.GetSet_LoopTimeRange2(p, false, loop, 0, 0, false)
  return {start_seconds=a, end_seconds=b}
end

-- Decode the low three transport bits in both REAPER Lua and LuaJIT.
function M.playback(p)
  local flags = reaper.GetPlayStateEx(p)
  return {playing=flags % 2 == 1, paused=flags % 4 >= 2,
          recording=flags % 8 >= 4, flags=flags}
end

function M.state(p)
  local cursor = reaper.GetCursorPositionEx(p)
  local _, _, bpm = reaper.TimeMap_GetTimeSigAtTime(p, cursor)
  local beat, measure = reaper.TimeMap2_timeToBeats(p, cursor)
  return {
    tempo_bpm = bpm, edit_cursor_seconds = cursor,
    cursor_bar = measure + 1, cursor_beat = beat + 1,
    play_position_seconds = reaper.GetPlayPositionEx(p),
    time_selection = range(p, false), loop_range = range(p, true),
    repeat_enabled = reaper.GetSetRepeatEx(p, -1) == 1,
    playback = M.playback(p)
  }
end

function M.status()
  local p, id, path = M.active()
  local s = M.state(p)
  s.revision = reaper.GetProjectStateChangeCount(p)
  s.project_id, s.project_path = id, path or ""
  s.project_name, s.reaper_version = reaper.GetProjectName(p), reaper.GetAppVersion()
  s.track_count, s.track_names = reaper.CountTracks(p), {}
  for i = 0, s.track_count - 1 do
    local ok, name = reaper.GetTrackName(reaper.GetTrack(p, i))
    assert(ok, "Cannot read track " .. (i + 1))
    s.track_names[i + 1] = name
  end
  return s
end

return M
