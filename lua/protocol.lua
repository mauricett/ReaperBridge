local M = {}

-- Replies use strings, finite numbers, booleans, records and dense arrays.
-- An empty table always denotes an array (e.g. zero tracks).
local function encode(value)
  local kind = type(value)
  if kind == "string" then
    return '"' .. value:gsub('[%z\1-\31"\\]', function(c)
      return string.format("\\u%04x", c:byte())
    end) .. '"'
  elseif kind == "number" then
    assert(math.abs(value) < math.huge, "Non-finite number")
    return (string.format("%.17g", value):gsub(",", "."))
  elseif kind == "boolean" then
    return tostring(value)
  end
  assert(kind == "table", "Unsupported reply type")
  local parts = {}
  if next(value) == nil or value[1] ~= nil then
    for i, item in ipairs(value) do parts[i] = encode(item) end
    return "[" .. table.concat(parts, ",") .. "]"
  end
  for key, item in pairs(value) do
    assert(type(key) == "string")
    parts[#parts+1] = encode(key) .. ":" .. encode(item)
  end
  return "{" .. table.concat(parts, ",") .. "}"
end

function M.dispatch(raw, session, commands, seen)
  local id = raw:match("^([a-f0-9]+) ")
  if not id or #id ~= 32 or #raw > 32768 then return end -- no safe reply address
  local reply = {id=id, session=session}
  local version, deadline, command, suffix =
    raw:match("^[a-f0-9]+ (v[123]) (%d+) ([a-z_]+)(.*)$")
  local args = {}
  if suffix and suffix ~= "" then
    for word in suffix:gmatch("[^ ]+") do args[#args+1] = word end
    if version == "v1" or suffix ~= " " .. table.concat(args, " ")
        or suffix:find("[^ a-z0-9.:_]") then deadline = nil end
  end
  if seen[id] then
    reply.error = "Duplicate request"
  elseif not deadline then
    reply.error = "Invalid request"
  elseif version ~= "v3" and #raw > 256 then
    reply.error = "Oversize request"
  elseif os.time() >= tonumber(deadline) then
    reply.error = "Expired request"
  elseif not commands[command] or (version == "v3") ~= (command == "edit")
      or (version == "v1") ~= (command == "status" or command == "stop") then
    reply.error = "Unknown command"
  else
    seen[id] = true
    local ok, result = pcall(commands[command], args, id)
    if ok then reply.result = result else reply.error = tostring(result) end
  end
  local ok, data = pcall(encode, reply)
  if not ok then
    data = encode({id=id, session=session, error="Failed to encode response"})
  end
  return id, data, ok and command == "stop" and reply.result ~= nil
end

return M
