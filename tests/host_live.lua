-- One-shot REAPER test, invoked by tests.host_live. The test-only operations
-- below are local to this script. They never enter the bridge's allowlist.
local here = debug.getinfo(1,"S").source:sub(2):match("^(.*[/\\])")
local runtime = here.."../runtime/"
local ticket = runtime.."host-test.req"
local f = io.open(ticket,"rb")
if not f then return end
local id, expires, revision = f:read("*l","*n","*n")
f:close()
if not id or not id:match("^%x+$") or #id~=32 or not expires or expires<=os.time()
    or not os.remove(ticket) then return end
local function run()
  local function load(name) return dofile(here.."../lua/"..name..".lua") end
  local project,position = load("commands/project"),load("position")
  local p,target,path = project.active()
  local function windows(s) return (s:gsub("\\","/"):lower()) end
  assert(windows(path)==windows(here.."BridgeCheck.RPP"),"Wrong test tab")
  assert(reaper.GetPlayStateEx(p)==0 and reaper.GetProjectStateChangeCount(p)==revision,
         "Transport or revision changed")
  assert(reaper.CountTracks(p)==2 and reaper.CountMediaItems(p)==2,"Expected clean fixture")
  local baseline = reaper.Undo_CanUndo2(p)
  local cursor = reaper.GetCursorPositionEx(p)
  local function selection()
    local ids = {}
    for i=0,reaper.CountSelectedTracks(p)-1 do
      ids[#ids+1]=reaper.GetTrackGUID(reaper.GetSelectedTrack(p,i))
    end
    for i=0,reaper.CountSelectedMediaItems(p)-1 do
      local _,guid=reaper.GetSetMediaItemInfo_String(reaper.GetSelectedMediaItem(p,i),"GUID","",false)
      ids[#ids+1]=guid
    end
    return table.concat(ids)
  end
  local selected = selection()
  local function at(i) return reaper.GetTrack(p,i) end
  local function take() return reaper.GetActiveTake(reaper.GetTrackMediaItem(at(2),0)) end
  local function compact(guid) return (guid:gsub("[^%x]",""):lower()) end
  local setup = {}
  function setup.fixture()
    return "Prepare silent test notes", function()
      assert(reaper.SetTempoTimeSigMarker(p,-1,2,-1,-1,60,3,4,false),"Tempo marker")
      reaper.InsertTrackInProject(p,2,0)
      local track = assert(at(2))
      local item = assert(reaper.CreateNewMIDIItemInProj(track,0,5,false))
      assert(reaper.SetMediaItemInfo_Value(item,"B_LOOPSRC",0))
      local tk = take()
      assert(reaper.MIDI_InsertNote(tk,true,true,0,240,1,62,81,false))
      assert(reaper.MIDI_InsertCC(tk,true,false,120,176,2,11,67))
      reaper.MIDI_Sort(tk)
      local _,it = reaper.GetSetMediaItemInfo_String(item,"GUID","",false)
      local _,tid = reaper.GetSetMediaItemTakeInfo_String(tk,"GUID","",false)
      return {item=compact(it),take=compact(tid)}
    end
  end
  function setup.fail()
    return "Injected partial write", function()
      assert(reaper.SetMediaTrackInfo_Value(at(2),"D_VOL",0.125))
      assert(reaper.GetMediaTrackInfo_Value(at(2),"D_VOL")==0.125)
      error("Injected failure")
    end
  end
  local edit = load("commands/edits")(project,position,{}, {},{read={},edit=setup},load("commands/midi"))
  local stack = {}
  local function call(op,...)
    local rev = tostring(reaper.GetProjectStateChangeCount(p))
    return edit({target,rev,op,...},compact(reaper.genGuid()))
  end
  local function write(op,...)
    local result = call(op,...)
    stack[#stack+1] = result.edit_id
    assert(result.undo_available,"Missing undo point")
    return result
  end
  local function undo()
    local result = call("undo",stack[#stack])
    assert(result.undone==table.remove(stack))
  end
  local function check(pitch)
    local _,notes = reaper.MIDI_CountEvts(take())
    assert(notes==1,"Unexpected note count")
    local ok,sel,mute,_,_,_,key = reaper.MIDI_GetNote(take(),0)
    assert(ok and sel and mute and key==pitch,"Note flags or pitch changed")
    local got,chosen,muted,ppq,kind,ch,cc,value = reaper.MIDI_GetCC(take(),0)
    assert(got and chosen and not muted and ppq==120 and kind==176 and ch==2
           and cc==11 and value==67,"Unexpected CC data")
    assert(selection()==selected,"Selection changed")
  end
  local ok,err = pcall(function()
    local clip = write("fixture","setup")
    check(62)
    assert(math.abs(position(p,"2:2.5")-3.5)<1e-8 and position(p,"3:1")==5)
    assert(not pcall(position,p,"2:4"),"Accepted beat outside 3/4")
    write("set_notes",clip.item,clip.take,"0","2:1","2:2.5","67","95","3")
    check(67)
    local _,_,_,start,finish = reaper.MIDI_GetNote(take(),0)
    assert(reaper.MIDI_GetProjTimeFromPPQPos(take(),start)==2)
    assert(math.abs(reaper.MIDI_GetProjTimeFromPPQPos(take(),finish)-3.5)<1e-8)
    local gain = reaper.GetMediaTrackInfo_Value(at(2),"D_VOL")
    local top = reaper.Undo_CanUndo2(p)
    local success,failure = pcall(call,"fail","test")
    assert(not success and failure:find("Injected failure") and failure:find("(undone)",1,true),failure)
    assert(reaper.GetMediaTrackInfo_Value(at(2),"D_VOL")==gain and reaper.Undo_CanUndo2(p)==top)
    check(67)
    undo()
    check(62)
  end)
  while #stack>0 do undo() end
  -- Inserting the slower tempo can move the cursor with the beats. Undo
  -- restores the tempo map but can leave the cursor at the new seconds.
  assert(project.active(target)==p and reaper.GetPlayStateEx(p)==0,"Fixture changed")
  if reaper.GetCursorPositionEx(p)~=cursor then
    reaper.SetEditCurPos2(p,cursor,false,false)
  end
  assert(reaper.Undo_CanUndo2(p)==baseline,"Prior undo entry changed")
  assert(selection()==selected and reaper.CountTracks(p)==2 and position(p,"3:1")==4)
  assert(ok,err)
end
reaper.defer(function() end) -- suppress automatic script undo point
local ok,err = pcall(run)
local result = runtime..id..".host"
local out = assert(io.open(result..".tmp","wb"))
out:write(ok and "ok" or tostring(err))
out:close()
assert(os.rename(result..".tmp",result))
