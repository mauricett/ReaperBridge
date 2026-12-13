-- Run via tests.test_lua only. Exercise the real polling loop and file protocol
-- inside a disposable copy. Never publish a session to a developer's runtime.
assert(io.open("simulation-only", "rb")):close()
table.unpack = table.unpack or unpack
utf8 = utf8 or {len=string.len}
local function fixed(v) return function() return v end end
local function noop() end
local guid, master = ("a"):rep(32), ("b"):rep(32)
local tab, path, flags, revision, serial = {}, "fixture", 0, 1, 0
local tracks = {{D_VOL=1, D_PAN=0}}
local blocks, undos, stack, before = 0, 0, {{label="Manual edit"}}
local fail, mode, locked, itemCount, now, tick, finish
local function uid()
  serial = serial + 1
  return string.format("%032x", serial) -- deliberately identical 8-digit prefixes
end
local function label() return stack[#stack].label end
reaper = {
  RecursiveCreateDirectory=noop, genGuid=uid,
  defer=function(f) tick=f end, atexit=function(f) finish=f end,
  time_precise=function() return now end,
  EnumProjects=function() return tab,path end, GetMasterTrack=fixed("master"),
  GetTrackGUID=function(t) return t=="master" and master or guid end,
  GetTrackName=function() return true,"track" end,
  GetTrack=function(_,i) return tracks[i+1] end, CountTracks=function() return #tracks end,
  GetProjectStateChangeCount=function() return revision end,
  GetPlayStateEx=function() return flags end,
  GetCursorPositionEx=fixed(0), GetPlayPositionEx=fixed(0),
  TimeMap_GetTimeSigAtTime=function() return 4,4,120 end,
  TimeMap2_timeToBeats=function() return 0,0 end,
  GetSet_LoopTimeRange2=function() return 0,0 end, GetSetRepeatEx=fixed(0),
  GetProjectName=fixed("fixture"), GetAppVersion=fixed("fake"),
  CountMediaItems=function() return itemCount end,
  GetMediaItem=function(_,i) return i+1 end,
  GetSetMediaItemInfo_String=function() return true,guid end,
  GetMediaItemInfo_Value=function(_,key) assert(key=="C_LOCK") return locked end,
  GetNumRegionsOrMarkers=fixed(0), GetTrackNumSends=fixed(0),
  GetMediaTrackInfo_Value=function(t,k) return t[k] or 0 end,
  SetMediaTrackInfo_Value=function(t,k,v)
    if k=="D_PAN" and fail then return false end
    t[k]=v
    return true
  end,
  Undo_BeginBlock2=function()
    before = {gain=tracks[1].D_VOL, pan=tracks[1].D_PAN}
    blocks = blocks+1
  end,
  Undo_EndBlock2=function(_,name)
    if mode=="unchanged" then return end
    before.label = mode=="unrelated" and "User action" or name
    stack[#stack+1] = before
    revision = revision+1
  end,
  Undo_CanUndo2=label,
  Undo_DoUndo2=function()
    undos = undos+1
    if mode=="refused" then return 0 end
    local entry = table.remove(stack)
    tracks[1].D_VOL, tracks[1].D_PAN = entry.gain,entry.pan
    revision = revision+1
    return 1
  end,
  UpdateArrange=noop
}
local function read(file)
  local f = io.open("runtime/"..file,"rb")
  if not f then return end
  local data = f:read("*a")
  f:close()
  return data
end
local function send(body, id, keep)
  id = id or uid()
  local session = read("active")
  local file = "runtime/"..session..".req"
  local f = assert(io.open(file,"wb"))
  f:write(id.." "..body)
  f:close()
  now = now+2
  local poll = assert(tick)
  tick = nil
  poll()
  assert(not read(session..".req"))
  local reply = session.."."..id..".json"
  local data = read(reply)
  if data and not keep then assert(os.remove("runtime/"..reply)) end
  return data,id
end
local function expect(pattern,body,id)
  local data,rid = send(body,id)
  assert(data and data:find(pattern,1,true),tostring(data))
  return rid
end
local function status()
  local data = send("v1 9999999999 status")
  return assert(data:match('"project_id":"(%x+)"'))
end
local function start()
  now = 0
  dofile("lua/bridge.lua")
  return status()
end
-- Native test runner must refuse even a fresh ticket on the wrong tab.
local function run_host()
  local token=uid()
  local f=assert(io.open("runtime/host-test.req","wb"))
  f:write(token.."\n9999999999\n"..revision.."\n")
  f:close()
  dofile("tests/host_live.lua")
  return assert(read(token..".host"))
end
assert(run_host():find("Wrong test tab") and blocks==0)

local project = start()
local function body(args, rev)
  return "v3 9999999999 edit "..project.." "..(rev or revision).." "..args
end
local mix = "set_mix "..guid.." 0.25 0.75"
local function reject(pattern,args,rev)
  local count = blocks
  expect(pattern,body(args,rev))
  assert(blocks==count)
end

-- Bad envelopes, an expired write and over-limit packets never enter a block.
expect("Expired", (body(mix):gsub("9999999999","1")))
expect("Invalid request",body(mix.." "))
expect("Unknown command","v2 9999999999 stop")
expect("Oversize","v2 9999999999 timeline "..("a"):rep(210))
assert(not send(body(mix)..("a"):rep(32768)))
assert(not send(body(mix),"bad"))
reject("revision",mix,0)
reject("Invalid GUID","set_mix abc 0 0")

tracks[2] = {}
reject("Ambiguous GUID",mix)
tracks[2] = nil
itemCount,locked = 2,1
reject("Ambiguous GUID","move "..guid.." 1")
itemCount = 1
for _,op in ipairs({"move","split","trim","delete_notes"}) do
  local args = op=="trim" and "0 1" or op=="delete_notes" and guid.." 0" or "1"
  reject("Item locked",op.." "..guid.." "..args)
end
locked=0
reject("Invalid position","move "..guid.." 1.")
itemCount = 2001
expect("Timeline exceeds","v2 9999999999 timeline "..project)
itemCount = 0
for _,value in ipairs({1,2,3,4,5,6,7}) do
  flags=value
  reject("Stop playback",mix)
  if flags >= 4 then
    for _,op in ipairs({"play","pause","halt","seek %s 1","selection %s clear",
                        "loop %s 0 1","repeat %s on"}) do
      local cmd = op:find(" ") and op:format(project) or op.." "..project
      expect("Transport locked","v2 9999999999 "..cmd)
    end
  end
end
flags=0
assert(blocks==0 and undos==0)
-- Real session takeover. The old script's exit handler must leave the new one alone.
local old,exit = read("active"),finish
local fresh = start()
exit()
assert(old~=read("active") and fresh~=project)
reject("Project changed",mix)
project=fresh
for _,change in ipairs({function() tab={} end, function() path="renamed" end,
                        function() master=uid() end}) do
  change()
  reject("Project changed",mix)
  project=status()
end
tracks = {}
expect('"tracks":[]',"v2 9999999999 timeline "..project)
tracks = {{D_VOL=1,D_PAN=0}}
local first,rid = send(body(mix),nil,true)
assert(first:find('"edit_id":"'..rid..'"',1,true))
assert(send(body(mix),rid)==first and blocks==1)
expect("Duplicate",body(mix),rid)
-- A setter fails after writing gain. No new point, despite the identical
-- operation and ID prefix. Popping here would undo the *previous* edit.
fail,mode=true,"unchanged"
expect("inspect project",body(mix))
assert(undos==0 and label():find(rid,1,true))
mode=nil
expect("(undone)",body("set_mix "..guid.." 0 0"))
assert(undos==1 and tracks[1].D_VOL==0.25 and tracks[1].D_PAN==0.5)
expect('"undone":"'..rid..'"',body("undo "..rid))
assert(undos==2 and tracks[1].D_VOL==1 and label()=="Manual edit")
fail=false
local nextID = expect('"edit_id"',body(mix))
revision=revision+1 -- manual edit without a new undo point
reject("Not the latest","undo "..nextID)
local lastID = expect('"edit_id"',body(mix))
stack[#stack].label="Manual edit"
reject("Not the latest","undo "..lastID)
fail,mode=true,"unrelated"
expect("inspect project",body(mix))
assert(undos==2 and label()=="User action")
mode="refused"
expect("inspect project",body(mix))
assert(undos==3)
expect('"stopped":true',"v1 9999999999 stop")
assert(not tick)
finish()
assert(not read("active"))

-- A tempo write can move the cursor even when the undo point is restored.
-- Fail setup immediately afterwards and require the original error to survive.
path,itemCount,tracks[2],mode="tests/BridgeCheck.RPP",2,{},nil
local cursor,prior=4,label()
reaper.CountSelectedTracks=fixed(0)
reaper.CountSelectedMediaItems=fixed(0)
reaper.GetCursorPositionEx=function() return cursor end
reaper.SetTempoTimeSigMarker=function() cursor=6 return true end
reaper.InsertTrackInProject=function() error("Injected setup failure") end
reaper.TimeMap2_beatsToTime=function(_,beat,bar) return 2*bar+beat/2 end
reaper.SetEditCurPos2=function(p,t,scroll,seek)
  assert(p==tab and not scroll and not seek and label()==prior)
  cursor=t
end
local message=run_host()
assert(message:find("Injected setup failure") and message:find("(undone)",1,true),message)
assert(cursor==4 and label()==prior)
