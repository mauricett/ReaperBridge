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
  if not id or #id ~= 32 then return end -- no safe reply address
  local reply = {id=id, session=session}
  local deadline, command = raw:match("^[a-f0-9]+ v1 (%d+) ([a-z_]+)$")
  if seen[id] then
    reply.error = "Duplicate request"
  elseif not deadline then
    reply.error = "Invalid v1 request"
  elseif os.time() >= tonumber(deadline) then
    reply.error = "Expired request"
  elseif not commands[command] then
    reply.error = "Unknown command"
  else
    seen[id] = true
    local ok, result = pcall(commands[command])
    if ok then reply.result = result else reply.error = tostring(result) end
  end
  local ok, data = pcall(encode, reply)
  if not ok then
    data = encode({id=id, session=session, error="Failed to encode response"})
  end
  return id, data, ok and command == "stop" and reply.result ~= nil
end

return M
