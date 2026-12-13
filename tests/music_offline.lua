-- Run from the repo root with Lua 5.3+ or nvim -u NONE -i NONE -n -l tests/music_offline.lua.
-- Simulate only the host calls exercised here. Real plugin loading needs tests.edits_live.
table.unpack = table.unpack or unpack
utf8 = utf8 or {len=string.len} -- only ASCII test inputs on LuaJIT
local track, item, take, other, bus = {}, {}, {}, {}, {}
local dest = string.rep("e",32)
local tr, it, tk, fx = string.rep("a",32), string.rep("b",32), string.rep("c",32), string.rep("d",32)
local count, revision, blocks, rolled, sorting, pooled = 0, 1, 0, 0, false, false
local notes, param, label, saved, saved_param = {}, 0.1
local function constant(x) return function() return x end end
local function noop() end
reaper = {
  CountTracks=constant(2), GetTrack=function(_,i) return i==0 and track or bus end,
  GetTrackGUID=function(t) return t==track and tr or dest end,
  CountMediaItems=function() return pooled and 2 or 1 end,
  GetMediaItem=function(_,i) return i == 0 and item or other end,
  GetSetMediaItemInfo_String=function(obj) return true, obj == item and it or "other" end,
  GetSetMediaItemTakeInfo_String=function() return true, tk end,
  GetMediaItemInfo_Value=function(_,key) return key == "D_LENGTH" and 4 or 0 end,
  GetPlayStateEx=constant(0), GetProjectStateChangeCount=function() return revision end,
  Undo_BeginBlock2=function()
    blocks=blocks+1
    saved,saved_param={},param
    for i,n in ipairs(notes) do saved[i]={table.unpack(n)} end
  end,
  Undo_EndBlock2=function(_,name) label=name revision=revision+1 end,
  Undo_CanUndo2=function() return label end,
  Undo_DoUndo2=function() rolled=rolled+1 notes,param=saved,saved_param return 1 end,
  UpdateArrange=noop, UpdateItemInProject=noop,
  EnumInstalledFX=function(i) return i < 130, "Synth"..i, tostring(i) end,
  TrackFX_GetCount=function() return count end,
  TrackFX_GetFXGUID=constant(fx), TrackFX_GetOffline=constant(false),
  TrackFX_GetFXName=function() return true, "Synth0" end,
  TrackFX_AddByName=function(_,name,rec,mode)
    assert(name=="Synth0" and not rec and mode==-1)
    count=1 return 0
  end,
  TrackFX_GetEnabled=constant(true), TrackFX_GetNumParams=constant(129),
  TrackFX_GetPreset=function() return true,"Init" end,
  TrackFX_GetParamName=function() return true,"Cutoff" end,
  TrackFX_GetParamIdent=function() return true,"freq" end,
  TrackFX_GetFormattedParamValue=function() return true,"1 kHz" end,
  TrackFX_GetParamNormalized=function() return param end,
  TrackFX_SetParamNormalized=function(_,_,_,v) param=v return true end,
  TrackFX_EndParamEdit=noop,
  CreateNewMIDIItemInProj=constant(item), SetMediaItemInfo_Value=constant(true),
  GetActiveTake=constant(take), GetTake=constant(take), CountTakes=constant(1),
  TakeIsMIDI=constant(true), GetMediaItemTake_Source=constant({}),
  GetMediaSourceFileName=constant(""),
  GetItemStateChunk=function(it)
    local notesText = it==item and "|POOLEDEVTS {FAKE}\n" or ""
    local pool = it==item and "{ABC-123}" or "{abc-123}"
    return true,"<ITEM\n"..notesText.."  POOLEDEVTS "..pool.."\n>\n"
  end,
  MIDI_CountEvts=function() return #notes,#notes,0,0 end,
  MIDI_GetPPQPosFromProjTime=function(_,t) return t*1920 end,
  MIDI_GetProjTimeFromPPQPos=function(_,t) return t/1920 end,
  MIDI_DisableSort=function() sorting=true end,
  MIDI_Sort=function() sorting=false table.sort(notes,function(a,b) return a[1]<b[1] end) end,
  MIDI_InsertNote=function(_,_,_,s,e,ch,p,v) assert(sorting) notes[#notes+1]={s,e,ch,p,v} return true end,
  MIDI_GetNote=function(_,i)
    local n=notes[i+1]
    return true,n[6] or false,n[7] or false,table.unpack(n,1,5)
  end,
  MIDI_SetNote=function(_,i,sel,mute,s,e,ch,p,v)
    assert(sorting and sel==nil and mute==nil) notes[i+1]={s,e,ch,p,v,notes[i+1][6],notes[i+1][7]} return true
  end,
  MIDI_DeleteNote=function(_,i) assert(sorting) return table.remove(notes,i+1) ~= nil end
}
local project={active=function(id) assert(id=="project","Wrong tab") return {},id end}
local edit, read = dofile("lua/commands/edits.lua")(project,function(_,s) return tonumber(s) end,
  {}, {}, dofile("lua/commands/fx.lua"), dofile("lua/commands/midi.lua"),
  dofile("lua/commands/mixer.lua"))
local function run(op,...)
  return edit({"project",tostring(revision),op,...},string.format("%032x",blocks+1))
end
local function reject(pattern,...)
  local before = blocks
  local ok,err = pcall(run,...)
  assert(not ok and err:find(pattern) and before==blocks,tostring(err))
end
assert(not pcall(read.installed_fx,{"wrong"}))
assert(read.installed_fx({"project"}).next_offset==128)
assert(#read.installed_fx({"project","128"}).plugins==2)
reject("exact name","add_fx",tr,"x666f6f")
local catalog=reaper.EnumInstalledFX
reaper.EnumInstalledFX=function(i) return i<2,"Synth0",tostring(i) end
reject("Ambiguous","add_fx",tr,"x53796e746830")
reaper.EnumInstalledFX=function(i) return true,"Synth"..i,tostring(i) end
reject("truncated","add_fx",tr,"x53796e746830")
reaper.EnumInstalledFX=catalog
assert(run("add_fx",tr,"x53796e746830").fx_guid==fx)
assert(read.track_fx({"project",tr}).effects[1].name=="Synth0")
assert(read.fx_params({"project",tr,fx,"128"}).params[1].index==128)
reject("not found","set_fx_params",tr,tk,"0","0.1")
reject("range","set_fx_params",tr,fx,"0","0.7","129","0")
reject("normalized","set_fx_params",tr,fx,"0","1.4")
reject("Duplicate","set_fx_params",tr,fx,"0","0.7","0","0")
assert(param==0.1)
assert(run("set_fx_params",tr,fx,"0","0.7").params[1].value==0.7)
local set=reaper.TrackFX_SetParamNormalized
reaper.TrackFX_SetParamNormalized=function(t,f,i,v)
  if i==1 then assert(param==0.5) return false end
  return set(t,f,i,v)
end
local ok,err=pcall(run,"set_fx_params",tr,fx,"0","0.5","1","0")
assert(not ok and err:find("Cannot set FX parameter") and rolled==1 and param==0.7)
reaper.TrackFX_SetParamNormalized=set
reaper.TrackFX_GetOffline=constant(true)
assert(read.track_fx({"project",tr}).effects[1].offline)
reject("offline","remove_fx",tr,fx)
reaper.TrackFX_GetOffline=constant(false)
count=2
reject("Ambiguous","enable_fx",tr,fx,"off")
count=1
local env
reaper.GetFXEnvelope=function(_,_,_,create)
  if create then env={{0,0.5}} end
  return env
end
reaper.CountEnvelopePoints=function(e) return #e end
reaper.CountAutomationItems=constant(0)
reaper.GetEnvelopePoint=function(e,i) return true,e[i+1][1],e[i+1][2],0,0 end
reaper.SetEnvelopePoint=function(e,i,t,v) e[i+1]={t,v} return true end
reaper.InsertEnvelopePoint=function(e,t,v) e[#e+1]={t,v} return true end
reject("increasing","add_fx_curve",tr,fx,"0","1","0","0","1")
assert(not env)
assert(run("add_fx_curve",tr,fx,"0","0","0.25","2","1").point_count==2)
assert(read.fx_points({"project",tr,fx,"0"}).points[1].value==0.25)
reject("already","add_fx_curve",tr,fx,"0","0","0.5")
reaper.GetMediaTrackInfo_Value=function(t,k) return t[k] or 0 end
reaper.SetMediaTrackInfo_Value=function(t,k,v) t[k]=v return true end
reaper.GetTrackNumSends=function(t) return t.send and 1 or 0 end
reaper.GetParentTrack=function(t) return t.parent end
reaper.CreateTrackSend=function(t,d) t.send={P_DESTTRACK=d} return 0 end
reaper.GetTrackSendInfo_Value=function(t,cat,i,k) assert(i==0 and cat==0) return t.send[k] or 0 end
reaper.SetTrackSendInfo_Value=function(t,cat,i,k,v) assert(i==0 and cat==0) t.send[k]=v return true end
reaper.RemoveTrackSend=function(t) t.send=nil return true end
assert(run("set_mix",tr,"0.5","0.25").pan==0.25 and track.D_PAN==-0.5)
bus.parent,bus.B_MAINSEND=track,1
reject("feedback","add_send",tr,dest,"0.1")
bus.parent,bus.B_MAINSEND=nil,0
assert(run("add_send",tr,dest,"0.1").sends[1].midi_flags==31)
reject("feedback","add_send",dest,tr,"0.1")
reject("exists","add_send",tr,dest,"0.2")
local sends,info=reaper.GetTrackNumSends,reaper.GetTrackSendInfo_Value
reaper.GetTrackNumSends=constant(2)
reaper.GetTrackSendInfo_Value=constant(bus)
reject("Ambiguous","send_gain",tr,dest,"1")
reject("Ambiguous","remove_send",tr,dest)
reaper.GetTrackNumSends,reaper.GetTrackSendInfo_Value=sends,info
assert(run("send_gain",tr,dest,"0.25").sends[1].gain==0.25)
assert(#run("remove_send",tr,dest).sends==0)
assert(run("create_midi",tr,"0","4").take_guid==tk)
for _,case in ipairs({{"CountTakes",2},{"GetMediaSourceFileName","outside.mid"},
                      {"GetMediaItemInfo_Value",1},{"GetItemStateChunk",false}}) do
  local key,value=table.unpack(case)
  local original=reaper[key]
  if key=="GetMediaItemInfo_Value" then
    reaper[key]=function(_,k) return k=="B_LOOPSRC" and 1 or 0 end
  elseif key=="GetItemStateChunk" then
    reaper[key]=function() return false,"" end
  else reaper[key]=constant(value) end
  reject(value==false and "Cannot verify" or "single non","insert_notes",it,tk,"0","1","60","90","1")
  reaper[key]=original
end
pooled=true
reject("pooled","insert_notes",it,tk,"0","1","60","90","1")
pooled=false
reject("GUID","insert_notes",it,fx,"0","1","60","90","1")
reject("outside","insert_notes",it,tk,"0","1","60","90","1","2","5","61","90","1")
reject("tick","insert_notes",it,tk,"0","0.00001","60","90","1")
assert(run("insert_notes",it,tk,"0","1","60","90","1","2","3","61","99","16").note_count==2)
assert(notes[2][3]==15 and not sorting)
reject("Overlapping","insert_notes",it,tk,"0.5","2","60","80","1")
reject("Duplicate","delete_notes",it,tk,"0","0")
notes[1][6],notes[1][7]=true,true
run("set_notes",it,tk,"0","1","2","64","75","2")
local row = read.midi_notes({"project",it}).notes[1]
assert(row.muted and row.selected and row.pitch==64 and row.start_seconds==1 and row.velocity==75 and row.channel==2)
run("set_notes",it,tk,"0","3","4","64","75","2","1","0","1","61","99","16")
assert(notes[1][4]==61 and notes[2][4]==64 and notes[2][6] and notes[2][7])
assert(run("delete_notes",it,tk,"0","1").note_count==0)
local insert=reaper.MIDI_InsertNote
reaper.MIDI_InsertNote=function(...) if #notes==1 then return false end return insert(...) end
local ok,err=pcall(run,"insert_notes",it,tk,"0","1","60","90","1","2","3","61","99","16")
assert(not ok and err:find("undone") and not sorting and rolled==2 and #notes==0)
print("Music command simulations passed")
