-- Ordinary track sends only. The master, hardware outputs and receives are
-- never edit targets. Pan uses 0..1 in the protocol, with center at 0.5.
local read, edit = {}, {}

local function destination(track, i)
  return assert(reaper.GetTrackSendInfo_Value(track, 0, i, "P_DESTTRACK"), "Missing send target")
end

local function mix(track)
  local function value(key) return reaper.GetMediaTrackInfo_Value(track, key) end
  local result = {gain=value("D_VOL"), pan=(value("D_PAN")+1)/2, pan_mode=value("I_PANMODE"),
                  muted=value("B_MUTE") ~= 0, main_send=value("B_MAINSEND") ~= 0, sends={}}
  for i = 0, reaper.GetTrackNumSends(track, 0)-1 do
    local function get(k) return reaper.GetTrackSendInfo_Value(track, 0, i, k) end
    result.sends[i+1] = {destination_guid=reaper.GetTrackGUID(destination(track, i)),
      gain=get("D_VOL"), muted=get("B_MUTE") ~= 0, mode=get("I_SENDMODE"),
      source_channels=get("I_SRCCHAN"), destination_channels=get("I_DSTCHAN"),
      midi_flags=get("I_MIDIFLAGS")}
  end
  return result
end

function read.track_mix(c, a)
  assert(#a == 1, "Expected track")
  return mix(c.track(a[1]))
end

function edit.set_mix(c, a)
  assert(#a == 3, "Expected track, gain and pan")
  local tr, gain, pan = c.track(a[1]), c.normalized(a[2]), c.normalized(a[3])
  assert(reaper.GetMediaTrackInfo_Value(tr, "I_PANMODE") ~= 6, "Dual pan unsupported")
  return "Set track level and pan", function()
    assert(reaper.SetMediaTrackInfo_Value(tr, "D_VOL", gain), "Cannot set gain")
    assert(reaper.SetMediaTrackInfo_Value(tr, "D_PAN", 2*pan-1), "Cannot set pan")
    return mix(tr)
  end
end

local function check_path(src, dest)
  local stack, seen, budget = {dest}, {}, 4096
  while #stack > 0 do
    local tr = table.remove(stack)
    assert(tr ~= src, "Send would create feedback")
    if not seen[tr] then
      seen[tr] = true
      local count = reaper.GetTrackNumSends(tr, 0)
      budget = budget-count-1
      assert(budget >= 0, "Routing graph too large")
      if reaper.GetMediaTrackInfo_Value(tr, "B_MAINSEND") ~= 0 then
        local parent = reaper.GetParentTrack(tr)
        if parent then stack[#stack+1] = parent end
      end
      for i = 0, count-1 do stack[#stack+1] = destination(tr, i) end
    end
  end
end

local function route(c, a, op)
  assert(#a == (op == "remove" and 2 or 3), "Expected source, destination and applicable gain")
  local src, dest = c.track(a[1]), c.track(a[2])
  assert(src ~= dest, "Cannot send to same track")
  local gain = a[3] and c.normalized(a[3])
  local index
  for i = 0, reaper.GetTrackNumSends(src, 0)-1 do
    if destination(src, i) == dest then
      assert(not index, "Ambiguous send")
      index = i
    end
  end
  if op == "add" then
    assert(not index, "Send already exists")
    check_path(src, dest)
  else
    assert(index, "Send not found")
    if op == "gain" then check_path(src, dest) end
  end
  local function set(key, value)
    assert(reaper.SetTrackSendInfo_Value(src, 0, index, key, value), "Cannot set " .. key)
  end
  return "Track send " .. op, function()
    if op == "remove" then
      assert(reaper.RemoveTrackSend(src, 0, index), "Cannot remove send")
    else
      if op == "add" then
        index = reaper.CreateTrackSend(src, dest)
        assert(index >= 0 and destination(src, index) == dest, "Cannot create send")
        set("I_MIDIFLAGS", 31)
        set("I_SRCCHAN", 0)
        set("I_DSTCHAN", 0)
        set("I_SENDMODE", 0)
        set("D_PAN", 0)
      end
      set("D_VOL", gain)
    end
    return mix(src)
  end
end

function edit.add_send(c, a) return route(c, a, "add") end
function edit.send_gain(c, a) return route(c, a, "gain") end
function edit.remove_send(c, a) return route(c, a, "remove") end

return {read=read, edit=edit}
