local read, edit = {}, {}
local page = 256

local function take_id(take)
  local ok, id = reaper.GetSetMediaItemTakeInfo_String(take, "GUID", "", false)
  assert(ok, "Missing take GUID")
  return id
end

local function inspect(item)
  local take = reaper.GetActiveTake(item)
  assert(take and reaper.TakeIsMIDI(take), "Expected active MIDI take")
  -- The first return can be zero on a valid empty take.
  local _, count = reaper.MIDI_CountEvts(take)
  assert(type(count) == "number" and count >= 0, "Cannot count MIDI notes")
  return take, count
end

local function note(take, i)
  local ok, selected, muted, start, finish, channel, pitch, velocity = reaper.MIDI_GetNote(take, i)
  assert(ok, "Cannot read MIDI note")
  return {index=i, selected=selected, muted=muted, start_ppq=start, end_ppq=finish,
          channel=channel+1, pitch=pitch, velocity=velocity}
end

function read.midi_notes(c, a)
  assert(#a == 1 or #a == 2, "Expected item and optional offset")
  local take, count = inspect(c.item(a[1]))
  local first = c.number(a[2] or "0", 0, count)
  local result = {take_guid=take_id(take), note_count=count, notes={}}
  for i = first, math.min(first+page, count)-1 do
    local n = note(take, i)
    n.start_seconds = reaper.MIDI_GetProjTimeFromPPQPos(take, n.start_ppq)
    n.end_seconds = reaper.MIDI_GetProjTimeFromPPQPos(take, n.end_ppq)
    table.insert(result.notes, n)
  end
  if first+page < count then result.next_offset = first+page end
  return result
end

function edit.create_midi(c, a)
  assert(#a == 3, "Expected track, start and end")
  local track, start, finish = c.track(a[1]), c.position(a[2]), c.position(a[3])
  assert(finish > start, "MIDI end must follow start")
  return "Create MIDI item", function()
    local item = assert(reaper.CreateNewMIDIItemInProj(track, start, finish, false),
                        "Cannot create MIDI item")
    assert(reaper.SetMediaItemInfo_Value(item, "B_LOOPSRC", 0), "Cannot disable looping")
    local take = inspect(item)
    local ok, id = reaper.GetSetMediaItemInfo_String(item, "GUID", "", false)
    assert(ok, "Missing item GUID")
    return {item_guid=id, take_guid=take_id(take)}
  end
end

-- Pooled copies can have distinct take GUIDs. Read only the pool marker from
-- item state, never write chunks. Refuse uncertain or unbounded scans.
local function unshared(p, item)
  local count, budget = reaper.CountMediaItems(p), 8*1024*1024
  assert(count <= 2000, "Project too large to check MIDI pools")
  local function chunk(it)
    local ok, s = reaper.GetItemStateChunk(it, "", false)
    budget = budget - #s
    assert(ok and budget >= 0 and s:match(">%s*$"), "Cannot verify MIDI pool")
    return s
  end
  -- Names and notes can contain a literal "POOLEDEVTS { ... }".
  -- Only trust a standalone state line and fail closed on ambiguity.
  local id
  for candidate in chunk(item):gmatch("\n[ \t]*POOLEDEVTS[ \t]+({[%x%-]+})[ \t]*\r?%f[\n]") do
    assert(not id, "Ambiguous MIDI pool identifier")
    id = candidate:lower()
  end
  assert(id, "Missing MIDI pool identifier")
  for i = 0, count-1 do
    local other = reaper.GetMediaItem(p, i)
    if other ~= item then
      for j = 0, reaper.CountTakes(other)-1 do
        local take = reaper.GetTake(other, j)
        if take and reaper.TakeIsMIDI(take) then
          assert(not chunk(other):lower():find(id, 1, true), "Cannot edit pooled MIDI")
          break
        end
      end
    end
  end
end

local function earlier(a, b)
  if a.start_ppq ~= b.start_ppq then return a.start_ppq < b.start_ppq end
  if a.channel ~= b.channel then return a.channel < b.channel end
  return a.pitch < b.pitch
end

local function plan_notes(take, count, changes, replaced, deleting)
  local notes = {}
  for i = 0, count-1 do
    if not replaced[i] then table.insert(notes, note(take, i)) end
  end
  if not deleting then
    for _, n in ipairs(changes) do
      n.selected, n.muted = false, false
      if n.index then
        local old = note(take, n.index)
        n.selected, n.muted = old.selected, old.muted
      end
      table.insert(notes, n)
    end
  end
  assert(#notes <= 8192, "Result would exceed 8192 notes")
  table.sort(notes, earlier)
  if deleting then return notes end
  local ends = {}
  for _, n in ipairs(notes) do
    local key = n.channel*128 + n.pitch
    assert(not ends[key] or ends[key] <= n.start_ppq, "Overlapping notes on same pitch and channel")
    ends[key] = n.end_ppq
  end
  return notes
end

-- Sorting can change indices. Check the resulting notes by musical position,
-- especially when a batch moves several starts past one another.
local function verify_notes(take, expected)
  local actual = {}
  for i = 1, #expected do actual[i] = note(take, i-1) end
  table.sort(actual, earlier)
  for i, n in ipairs(expected) do
    local got = actual[i]
    assert(got.start_ppq == n.start_ppq and got.end_ppq == n.end_ppq
           and got.selected == n.selected and got.muted == n.muted
           and got.channel == n.channel and got.pitch == n.pitch and got.velocity == n.velocity,
           "Unexpected MIDI note after sorting")
  end
end

local function prepare(c, a, op, width)
  assert(#a > 2 and #a <= 2+256*width and (#a-2)%width == 0,
         "Expected item, take and 1-256 complete note records")
  local item = c.item(a[1])
  local take, count = inspect(item)
  assert(take_id(take):gsub("[^%x]", ""):lower() == a[2], "Active take GUID changed")
  assert(count <= 8192, "Too many notes for a single edit")
  local function get(k) return reaper.GetMediaItemInfo_Value(item, k) end
  assert(reaper.CountTakes(item) == 1 and get("B_LOOPSRC") == 0
         and reaper.GetMediaSourceFileName(reaper.GetMediaItemTake_Source(take)) == "",
         "Edit requires a single non-looped in-project MIDI take")
  unshared(c.p, item)
  local start = get("D_POSITION")
  local finish = start + get("D_LENGTH")
  local function tick(value)
    local t = c.position(value)
    assert(t >= start-1e-8 and t <= finish+1e-8, "Note outside item")
    return math.floor(reaper.MIDI_GetPPQPosFromProjTime(take, t)+0.5)
  end
  local changes, seen = {}, {}
  for i = 3, #a, width do
    local n, j = {}, i
    if op ~= "insert" then
      n.index = c.number(a[j], 0, count-1)
      assert(not seen[n.index], "Duplicate note index")
      seen[n.index], j = true, j+1
    end
    if op ~= "delete" then
      n.start_ppq, n.end_ppq = tick(a[j]), tick(a[j+1])
      assert(n.end_ppq > n.start_ppq, "Note must span at least one tick")
      n.pitch = c.number(a[j+2], 0, 127)
      n.velocity = c.number(a[j+3], 1, 127)
      n.channel = c.number(a[j+4], 1, 16)
    end
    table.insert(changes, n)
  end
  local expected = plan_notes(take, count, changes, seen, op == "delete")
  if op ~= "insert" then table.sort(changes, function(x,y) return x.index > y.index end) end
  local function write()
    for _, n in ipairs(changes) do
      if op == "delete" then
        assert(reaper.MIDI_DeleteNote(take, n.index), "Cannot delete note")
      elseif op == "set" then
        assert(reaper.MIDI_SetNote(take, n.index, nil, nil, n.start_ppq, n.end_ppq,
               n.channel-1, n.pitch, n.velocity, true), "Cannot update note")
      else
        assert(reaper.MIDI_InsertNote(take, false, false, n.start_ppq, n.end_ppq,
               n.channel-1, n.pitch, n.velocity, true), "Cannot insert note")
      end
    end
  end
  return "MIDI " .. op .. " (" .. #changes .. ")", function()
    reaper.MIDI_DisableSort(take)
    local ok, err = pcall(write)
    reaper.MIDI_Sort(take)
    assert(ok, err)
    reaper.UpdateItemInProject(item)
    local _, after = inspect(item)
    local delta = op == "insert" and #changes or op == "delete" and -#changes or 0
    assert(after == count+delta, "Unexpected MIDI note count")
    verify_notes(take, expected)
    return {take_guid=take_id(take), note_count=after, changed=#changes}
  end
end

function edit.insert_notes(c, a) return prepare(c, a, "insert", 5) end
function edit.set_notes(c, a) return prepare(c, a, "set", 6) end
function edit.delete_notes(c, a) return prepare(c, a, "delete", 1) end

return {read=read, edit=edit}
