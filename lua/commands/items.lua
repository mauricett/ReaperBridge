local M = {}

local function guid(it)
  local ok, value = reaper.GetSetMediaItemInfo_String(it, "GUID", "", false)
  assert(ok, "Missing item GUID")
  return value
end

local function get(it, key) return reaper.GetMediaItemInfo_Value(it, key) end
local function set(it, key, value)
  assert(reaper.SetMediaItemInfo_Value(it, key, value), "Could not set " .. key)
end

local function create(track, start, duration)
  local it = assert(reaper.AddMediaItemToTrack(track), "Cannot create item")
  set(it, "D_POSITION", start)
  set(it, "D_LENGTH", duration)
  set(it, "B_LOOPSRC", 0)
  return it
end

function M.lyrics(c, a)
  assert(#a >= 4 and (#a-1) % 3 == 0 and #a <= 385, "Expected track and 1-128 lyric triples")
  local track, lines = c.track(a[1]), {}
  for i = 2, #a, 3 do
    local start, finish, text = c.position(a[i]), c.position(a[i+1]), c.text(a[i+2])
    assert(start < finish, "Lyric end must follow start")
    lines[#lines+1] = {start=start, duration=finish-start, text=text}
  end
  return "Place " .. #lines .. " lyric item(s)", function()
    local ids = {}
    for i, line in ipairs(lines) do
      local it = create(track, line.start, line.duration)
      assert(reaper.GetSetMediaItemInfo_String(it, "P_NOTES", line.text, true))
      ids[i] = guid(it)
    end
    return {item_guids=ids}
  end
end

local audio_types = {wav=true, mp3=true, flac=true, aiff=true, aif=true, ogg=true}

function M.import_audio(c, a)
  assert(#a == 3, "Expected track, position and audio path")
  local track, start, path = c.track(a[1]), c.position(a[2]), c.text(a[3])
  local ext = path:lower():match("%.([a-z0-9]+)$")
  assert(path:match("^%a:[/\\]") and not path:sub(3):find(":") and audio_types[ext],
         "Expected absolute Windows audio file path")
  assert(reaper.file_exists(path), "Audio file not found")
  local src = assert(reaper.PCM_Source_CreateFromFileEx(path, true), "Cannot open audio")
  local function cleanup()
    if src then reaper.PCM_Source_Destroy(src) end
  end
  local duration, qn = reaper.GetMediaSourceLength(src)
  if qn or not (duration > 0 and duration < math.huge) or reaper.GetMediaSourceNumChannels(src) < 1 then
    cleanup()
    error("Expected nonempty audio")
  end
  return "Import audio", function()
    local it = create(track, start, duration)
    local take = assert(reaper.AddTakeToMediaItem(it), "Cannot create take")
    local old = reaper.GetMediaItemTake_Source(take)
    assert(reaper.SetMediaItemTake_Source(take, src), "Cannot assign audio")
    src = nil -- REAPER owns the assigned source
    if old then reaper.PCM_Source_Destroy(old) end
    assert(reaper.GetSetMediaItemTakeInfo_String(take, "P_NAME", path:match("[^/\\]+$"), true))
    return {item_guid=guid(it), duration_seconds=duration}
  end, cleanup
end

function M.move(c, a)
  assert(#a == 2 or #a == 3, "Expected item, position and optional destination track")
  local it, start = c.item(a[1]), c.position(a[2])
  local dest = a[3] and c.track(a[3])
  if dest == reaper.GetMediaItemTrack(it) then dest = nil end
  assert(dest or start ~= get(it, "D_POSITION"), "Item is already there")
  return "Move item", function()
    if dest then assert(reaper.MoveMediaItemToTrack(it, dest)) end
    set(it, "D_POSITION", start)
    return {item_guid=guid(it)}
  end
end

function M.split(c, a)
  assert(#a == 2, "Expected item and position")
  local it, at = c.item(a[1]), c.position(a[2])
  local start = get(it, "D_POSITION")
  assert(at > start and at < start + get(it, "D_LENGTH"), "Split outside item")
  return "Split item", function()
    local right = assert(reaper.SplitMediaItem(it, at), "Cannot split item")
    return {left_guid=guid(it), right_guid=guid(right)}
  end
end

function M.trim(c, a)
  assert(#a == 3, "Expected item and new start and end")
  local it, start, finish = c.item(a[1]), c.position(a[2]), c.position(a[3])
  local old, length = get(it, "D_POSITION"), get(it, "D_LENGTH")
  assert(old <= start and start < finish and finish <= old + length
         and (old < start or finish < old + length), "Trim must shorten inside item")
  local n = reaper.CountTakes(it)
  local take, offset
  if n > 0 then
    take = reaper.GetActiveTake(it)
    assert(n == 1 and take and not reaper.TakeIsMIDI(take)
      and reaper.GetTakeNumStretchMarkers(take) == 0 and reaper.CountTakeEnvelopes(take) == 0
      and get(it, "B_LOOPSRC") == 0, "Trim supports notes and simple non-looped audio only")
    offset = reaper.GetMediaItemTakeInfo_Value(take, "D_STARTOFFS")
      + (start-old) * reaper.GetMediaItemTakeInfo_Value(take, "D_PLAYRATE")
  end
  return "Trim item", function()
    if take then assert(reaper.SetMediaItemTakeInfo_Value(take, "D_STARTOFFS", offset)) end
    set(it, "D_POSITION", start)
    set(it, "D_LENGTH", finish-start)
    return {item_guid=guid(it)}
  end
end

return M
