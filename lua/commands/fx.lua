-- Top-level normal track FX. Chain indices are resolved afresh for every request.
local read, edit = {}, {}
local page, catalog_limit = 128, 16384

function read.installed_fx(c, a)
  assert(#a <= 1, "Expected optional catalog offset")
  local first = c.number(a[1] or "0", 0, catalog_limit-1)
  local result = {plugins={}}
  for i = first, first+page do
    local ok, name, ident = reaper.EnumInstalledFX(i)
    if not ok then break end
    if i == first+page or i >= catalog_limit then
      if i < catalog_limit then result.next_offset = i else result.truncated = true end
      break
    end
    table.insert(result.plugins, {index=i, name=name, ident=ident})
  end
  return result
end

local function describe(tr, fx)
  local ok, name = reaper.TrackFX_GetFXName(tr, fx)
  assert(ok, "Cannot read FX name")
  local offline = reaper.TrackFX_GetOffline(tr, fx)
  local row = {index=fx, fx_guid=reaper.TrackFX_GetFXGUID(tr, fx), name=name,
               enabled=reaper.TrackFX_GetEnabled(tr, fx), offline=offline}
  if not offline then
    row.param_count = reaper.TrackFX_GetNumParams(tr, fx)
    local _, preset = reaper.TrackFX_GetPreset(tr, fx)
    row.preset = preset
  end
  return row
end

function read.track_fx(c, a)
  assert(#a == 1, "Expected track GUID")
  local tr, chain = c.track(a[1]), {}
  local count = reaper.TrackFX_GetCount(tr)
  assert(count <= 512, "FX chain too large")
  for i = 0, count-1 do chain[i+1] = describe(tr, i) end
  return {effects=chain}
end

local function target(c, a)
  local tr, id, found = c.track(a[1]), a[2]
  assert(#id == 32 and id:match("^%x+$"), "Invalid FX GUID")
  for i = 0, reaper.TrackFX_GetCount(tr)-1 do
    if reaper.TrackFX_GetFXGUID(tr, i):gsub("[^%x]", ""):lower() == id then
      assert(not found, "Ambiguous FX GUID")
      found = i
    end
  end
  assert(found, "FX GUID not found on track")
  assert(not reaper.TrackFX_GetOffline(tr, found), "FX offline")
  return tr, found
end

local function parameter(tr, fx, index)
  local _, name = reaper.TrackFX_GetParamName(tr, fx, index)
  local _, ident = reaper.TrackFX_GetParamIdent(tr, fx, index)
  local _, display = reaper.TrackFX_GetFormattedParamValue(tr, fx, index)
  return {index=index, name=name, ident=ident, display=display,
          value=reaper.TrackFX_GetParamNormalized(tr, fx, index)}
end

function read.fx_params(c, a)
  assert(#a == 2 or #a == 3, "Expected track, FX and optional offset")
  local tr, fx = target(c, a)
  local result = describe(tr, fx)
  local first = c.number(a[3] or "0", 0, result.param_count)
  result.params = {}
  for i = first, math.min(first+page, result.param_count)-1 do
    table.insert(result.params, parameter(tr, fx, i))
  end
  if first+page < result.param_count then result.next_offset = first+page end
  return result
end

local function name(c, encoded)
  local s = c.text(encoded)
  assert(#s <= 255 and not s:find("%c"), "Expected short single-line name")
  return s
end

function edit.add_fx(c, a)
  assert(#a == 2, "Expected track and installed plugin name")
  local tr, wanted = c.track(a[1]), name(c, a[2])
  local count = reaper.TrackFX_GetCount(tr)
  assert(count < 512, "FX chain full")
  -- REAPER accepts fuzzy searches and paths. Only pass known catalog names.
  local found = false
  for i = 0, catalog_limit-1 do
    local ok, candidate = reaper.EnumInstalledFX(i)
    if not ok then break end
    if candidate == wanted then
      assert(not found, "Ambiguous installed FX name")
      found = true
    end
  end
  assert(found, "Use an exact name from installed_fx")
  assert(not reaper.EnumInstalledFX(catalog_limit), "Cannot verify unique name in truncated catalog")
  return "Add FX", function()
    local fx = reaper.TrackFX_AddByName(tr, wanted, false, -1)
    assert(fx == count and reaper.TrackFX_GetCount(tr) == count+1, "FX insert failed")
    local row = describe(tr, fx)
    assert(row.name == wanted and not row.offline, "Unexpected or offline plugin")
    return row
  end
end

function edit.enable_fx(c, a)
  assert(#a == 3 and (a[3] == "on" or a[3] == "off"), "Expected track, FX and on/off")
  local tr, fx = target(c, a)
  local value = a[3] == "on"
  assert(reaper.TrackFX_GetEnabled(tr, fx) ~= value, "FX already in requested state")
  return value and "Enable FX" or "Bypass FX", function()
    reaper.TrackFX_SetEnabled(tr, fx, value)
    assert(reaper.TrackFX_GetEnabled(tr, fx) == value, "FX state unchanged")
    return describe(tr, fx)
  end
end

function edit.remove_fx(c, a)
  assert(#a == 2, "Expected track and FX")
  local tr, fx = target(c, a)
  local row = describe(tr, fx)
  return "Remove FX", function()
    assert(reaper.TrackFX_Delete(tr, fx), "Cannot remove FX")
    return {removed=row.fx_guid}
  end
end

function edit.fx_preset(c, a)
  assert(#a == 3, "Expected track, FX and preset name")
  local tr, fx = target(c, a)
  local preset = name(c, a[3])
  return "Load FX preset", function()
    assert(reaper.TrackFX_SetPreset(tr, fx, preset), "Cannot load preset")
    return describe(tr, fx)
  end
end

function edit.set_fx_params(c, a)
  assert(#a >= 4 and #a <= 258 and #a % 2 == 0, "Expected track, FX and 1-128 index/value pairs")
  local tr, fx = target(c, a)
  local count, changes, seen = reaper.TrackFX_GetNumParams(tr, fx), {}, {}
  for i = 3, #a, 2 do
    local index = c.number(a[i], 0, count-1)
    local value = c.normalized(a[i+1])
    assert(not seen[index], "Duplicate parameter index")
    seen[index] = true
    changes[#changes+1] = {index=index, value=value}
  end
  return "Set FX parameters", function()
    for _, change in ipairs(changes) do
      assert(reaper.TrackFX_SetParamNormalized(tr, fx, change.index, change.value),
             "Cannot set FX parameter")
      reaper.TrackFX_EndParamEdit(tr, fx, change.index)
    end
    local params = {}
    for i, change in ipairs(changes) do params[i] = parameter(tr, fx, change.index) end
    return {fx_guid=reaper.TrackFX_GetFXGUID(tr, fx), params=params}
  end
end

function edit.move_fx(c, a)
  assert(#a == 3, "Expected track, FX and destination index")
  local tr, fx = target(c, a)
  local dest = c.number(a[3], 0, reaper.TrackFX_GetCount(tr)-1)
  assert(dest ~= fx, "FX already in position")
  local id = reaper.TrackFX_GetFXGUID(tr, fx)
  return "Reorder FX", function()
    reaper.TrackFX_CopyToTrack(tr, fx, tr, dest, true)
    assert(reaper.TrackFX_GetFXGUID(tr, dest) == id, "FX move failed")
    return describe(tr, dest)
  end
end

local function envelope(c, a)
  local tr, fx = target(c, a)
  local index = c.number(a[3], 0, reaper.TrackFX_GetNumParams(tr, fx)-1)
  return tr, fx, index, reaper.GetFXEnvelope(tr, fx, index, false)
end

function read.fx_points(c, a)
  assert(#a == 3, "Expected track, FX and parameter")
  local _, _, _, env = envelope(c, a)
  local result = {exists=not not env, points={}}
  if env then
    result.automation_items = reaper.CountAutomationItems(env)
    local count = reaper.CountEnvelopePoints(env)
    assert(count <= 2048, "Too many envelope points")
    for i = 0, count-1 do
      local ok, t, value, shape, tension = reaper.GetEnvelopePoint(env, i)
      assert(ok, "Cannot read envelope")
      result.points[i+1] = {time_seconds=t, value=value, shape=shape, tension=tension}
    end
  end
  return result
end

function edit.add_fx_curve(c, a)
  assert(#a >= 5 and #a <= 515 and #a%2 == 1, "Expected 1-256 time/value pairs")
  local tr, fx, index, env = envelope(c, a)
  assert(not env, "Parameter already has an envelope")
  local points, last = {}, -1
  for i = 4, #a, 2 do
    local t = c.position(a[i])
    assert(t > last+1e-8, "Expected increasing automation times")
    points[#points+1] = {t=t, value=c.normalized(a[i+1])}
    last = t
  end
  return "Create FX automation", function()
    local e = assert(reaper.GetFXEnvelope(tr, fx, index, true), "Cannot create FX envelope")
    -- Keep REAPER's initial value unless the first point replaces it.
    local count = reaper.CountEnvelopePoints(e)
    assert(count <= 1, "Unexpected initial envelope")
    if count == 1 then
      local ok, t = reaper.GetEnvelopePoint(e, 0)
      assert(ok and math.abs(t) < 1e-8, "Unexpected initial point")
    end
    for i, point in ipairs(points) do
      if i == 1 and count == 1 and point.t < 1e-8 then
        assert(reaper.SetEnvelopePoint(e, 0, 0, point.value, 0, 0, false, false))
      else
        assert(reaper.InsertEnvelopePoint(e, point.t, point.value, 0, 0, false, false))
      end
    end
    return {point_count=reaper.CountEnvelopePoints(e)}
  end
end

return {read=read, edit=edit}
