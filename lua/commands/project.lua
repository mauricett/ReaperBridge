-- Take one synchronous snapshot of the active tab. No yields inside commands.
return function()
  local project, path = reaper.EnumProjects(-1, "")
  assert(project, "No active project")
  local cursor = reaper.GetCursorPositionEx(project)
  local _, _, bpm = reaper.TimeMap_GetTimeSigAtTime(project, cursor)
  local names = {}
  for i = 0, reaper.CountTracks(project) - 1 do
    local ok, name = reaper.GetTrackName(reaper.GetTrack(project, i))
    assert(ok, "Cannot read track " .. (i + 1))
    names[i + 1] = name
  end
  local flags = reaper.GetPlayStateEx(project)
  return {
    reaper_version = reaper.GetAppVersion(),
    project_name = reaper.GetProjectName(project),
    project_path = path or "",
    track_count = #names,
    track_names = names,
    tempo_bpm = bpm,
    edit_cursor_seconds = cursor,
    playback = {
      playing = flags & 1 ~= 0,
      paused = flags & 2 ~= 0,
      recording = flags & 4 ~= 0,
      flags = flags
    }
  }
end
