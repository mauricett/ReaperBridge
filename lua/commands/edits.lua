-- Prepare and validate everything in one callback before opening an undo block.
-- Only the returned apply function may modify the project.
local function text(encoded)
  assert(encoded:match("^x%x+$") and #encoded % 2 == 1, "Invalid encoded text")
  local s = encoded:sub(2):gsub("%x%x", function(pair)
    return string.char(tonumber(pair, 16))
  end)
  assert(utf8.len(s) and not s:find("%z") and s:find("%S"), "Invalid UTF-8 or empty text")
  return s
end

local function find(p, guid, count, get, identify)
  assert(#guid == 32 and guid:match("^%x+$"), "Invalid GUID")
  local found
  for i = 0, count(p) - 1 do
    local obj = get(p, i)
    if identify(obj):gsub("[^%x]", ""):lower() == guid then
      assert(not found, "Ambiguous GUID")
      found = obj
    end
  end
  return assert(found, "Target GUID not found")
end

local function number(s, low, high)
  local n = s and #s <= 9 and s:match("^%d+$") and tonumber(s)
  assert(n and n >= low and n <= high, "Integer outside allowed range")
  return n
end

local function normalized(s)
  assert(s == "0" or s == "1" or s:match("^0%.%d+$") or s:match("^1%.0+$"),
         "Expected normalized parameter")
  return tonumber(s)
end

local function context(p, position, reading)
  local function track(guid)
    return find(p, guid, reaper.CountTracks, reaper.GetTrack, reaper.GetTrackGUID)
  end
  local function item(guid)
    local obj = find(p, guid, reaper.CountMediaItems, reaper.GetMediaItem, function(it)
      local ok, id = reaper.GetSetMediaItemInfo_String(it, "GUID", "", false)
      assert(ok, "Missing item GUID")
      return id
    end)
    assert(reading or math.floor(reaper.GetMediaItemInfo_Value(obj, "C_LOCK")) % 2 == 0, "Item locked")
    return obj
  end
  return {p=p, text=text, track=track, item=item, number=number, normalized=normalized,
          position=function(value) return position(p, value) end}
end

return function(project, position, tracks, items, ...)
  local history = {}
  local reads, writes = {}, {}
  for _, module in ipairs({...}) do
    for op, fn in pairs(module.read) do
      reads[op] = function(args)
        assert(args[1], "Expected project ID")
        local p, target = project.active(args[1])
        local result = fn(context(p, position, true), {table.unpack(args, 2)})
        result.project_id, result.revision = target, reaper.GetProjectStateChangeCount(p)
        return result
      end
    end
    for op, fn in pairs(module.edit) do writes[op] = fn end
  end
  local function edit(args, id)
    assert(#args >= 4, "Expected project, revision, operation and arguments")
    local p, target = project.active(args[1])
    local revision = reaper.GetProjectStateChangeCount(p)
    assert(tostring(revision) == args[2], "Project changed. Inspect the new revision.")
    assert(reaper.GetPlayStateEx(p) == 0, "Stop playback before editing")
    local op = args[3]
    local a = {table.unpack(args, 4)}
    if op == "undo" then
      local entry = history[a[1]]
      assert(#a == 1 and entry and entry.target == target
             and entry.label == reaper.Undo_CanUndo2(p), "Not the latest bridge edit")
      assert(reaper.Undo_DoUndo2(p) ~= 0, "REAPER could not undo")
      history[a[1]] = nil
      return {undone=a[1], revision=reaper.GetProjectStateChangeCount(p)}
    end

    local prepare = assert(tracks[op] or items[op] or writes[op], "Unknown edit")
    local name, apply, cleanup = prepare(context(p, position), a)
    local label = "Mika: " .. name .. " [" .. id:sub(1, 8) .. "]"
    reaper.Undo_BeginBlock2(p)
    local ok, result = pcall(apply)
    reaper.Undo_EndBlock2(p, label, -1)
    if cleanup then cleanup() end
    if not ok then
      -- Never undo an unrelated user action on an API failure.
      local rolled_back = reaper.Undo_CanUndo2(p) == label and reaper.Undo_DoUndo2(p) ~= 0
      error(tostring(result) .. (rolled_back and " (undone)" or " (inspect project)"))
    end
    if tracks[op] then reaper.TrackList_AdjustWindows(false) end
    reaper.UpdateArrange()
    history[id] = {label=label, target=target}
    result.edit_id, result.revision, result.undo_label = id, reaper.GetProjectStateChangeCount(p), label
    return result
  end
  return edit, reads
end
