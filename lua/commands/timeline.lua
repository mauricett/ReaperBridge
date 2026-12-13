local function read_string(fn, obj, key)
  local ok, value = fn(obj, key, "", false)
  assert(ok, "Cannot read " .. key)
  return value
end

local function take_info(take, active, index)
  if not take then return {index=index, empty=true} end
  local source = reaper.GetMediaItemTake_Source(take)
  return {
    index=index, active=take == active, name=reaper.GetTakeName(take) or "",
    is_midi=reaper.TakeIsMIDI(take),
    guid=read_string(reaper.GetSetMediaItemTakeInfo_String, take, "GUID"),
    source_path=source and reaper.GetMediaSourceFileName(source) or "",
    offset_seconds=reaper.GetMediaItemTakeInfo_Value(take, "D_STARTOFFS"),
    play_rate=reaper.GetMediaItemTakeInfo_Value(take, "D_PLAYRATE")
  }
end

local function item_info(item, reserve)
  local function value(key) return reaper.GetMediaItemInfo_Value(item, key) end
  local active, takes = reaper.GetActiveTake(item), {}
  local n = reaper.CountTakes(item)
  reserve(n)
  for i = 0, n - 1 do
    takes[i+1] = take_info(reaper.GetTake(item, i), active, i+1)
  end
  return {
    guid=read_string(reaper.GetSetMediaItemInfo_String, item, "GUID"),
    notes=read_string(reaper.GetSetMediaItemInfo_String, item, "P_NOTES"),
    start_seconds=value("D_POSITION"), duration_seconds=value("D_LENGTH"),
    fade_in_seconds=value("D_FADEINLEN"), fade_out_seconds=value("D_FADEOUTLEN"),
    auto_fade_in_seconds=value("D_FADEINLEN_AUTO"),
    auto_fade_out_seconds=value("D_FADEOUTLEN_AUTO"), takes=takes
  }
end

local function landmarks(p, result)
  for i = 0, reaper.GetNumRegionsOrMarkers(p) - 1 do
    local obj = assert(reaper.GetRegionOrMarker(p, i, ""))
    local function get(k) return reaper.GetRegionOrMarkerInfo_Value(p, obj, k) end
    local function str(k)
      local ok, value = reaper.GetSetRegionOrMarkerInfo_String(p, obj, k, "", false)
      assert(ok, "Cannot read marker " .. k)
      return value
    end
    local row = {guid=str("GUID"), number=get("I_NUMBER"),
                 name=str("P_NAME"), start_seconds=get("D_STARTPOS")}
    local list = result.markers
    if get("B_ISREGION") ~= 0 then
      list, row.end_seconds = result.regions, get("D_ENDPOS")
    end
    list[#list+1] = row
  end
end

return function(project, expected)
  local p, id, path = project.active(expected)
  local result = {revision=reaper.GetProjectStateChangeCount(p), project_id=id, project_path=path or "", tracks={}, markers={}, regions={}}
  -- Keep one synchronous snapshot bounded until paging is needed.
  local remaining = 2000
  local function reserve(n)
    remaining = remaining - n
    assert(remaining >= 0, "Timeline exceeds 2000 objects")
  end
  reserve(reaper.CountTracks(p) + reaper.CountMediaItems(p) + reaper.GetNumRegionsOrMarkers(p))
  for i = 0, reaper.CountTracks(p) - 1 do
    local tr = reaper.GetTrack(p, i)
    local ok, name = reaper.GetTrackName(tr)
    assert(ok, "Cannot read track")
    local row = {index=i+1, guid=reaper.GetTrackGUID(tr), name=name, items={}}
    for j = 0, reaper.CountTrackMediaItems(tr) - 1 do
      row.items[j+1] = item_info(reaper.GetTrackMediaItem(tr, j), reserve)
    end
    result.tracks[i+1] = row
  end
  landmarks(p, result)
  return result
end
