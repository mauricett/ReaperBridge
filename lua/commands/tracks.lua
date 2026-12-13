local M = {}

local function name(c, encoded)
  local value = c.text(encoded)
  assert(#value <= 255 and not value:find("%c"), "Expected short single-line name")
  return value
end

local function set_name(tr, value)
  assert(reaper.GetSetMediaTrackInfo_String(tr, "P_NAME", value, true))
  return {track_guid=reaper.GetTrackGUID(tr)}
end

function M.add_track(c, a)
  assert(#a == 1, "Expected name")
  local value = name(c, a[1])
  local index = reaper.CountTracks(c.p)
  return "Add track " .. value, function()
    reaper.InsertTrackInProject(c.p, index, 0)
    return set_name(assert(reaper.GetTrack(c.p, index)), value)
  end
end

function M.rename_track(c, a)
  assert(#a == 2, "Expected track and name")
  local tr, value = c.track(a[1]), name(c, a[2])
  local ok, old = reaper.GetSetMediaTrackInfo_String(tr, "P_NAME", "", false)
  assert(ok and old ~= value, "Track already has that name or cannot be read")
  return "Rename track to " .. value, function() return set_name(tr, value) end
end

return M
