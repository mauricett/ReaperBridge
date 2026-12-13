return function(root, session)
  local M = {}
  local inbox = root .. session .. ".req"
  local active = root .. "active"

  local function publish(path, data)
    local tmp = path .. "." .. session .. ".tmp"
    local f = assert(io.open(tmp, "wb"))
    local written, err = f:write(data)
    local closed, close_err = f:close()
    assert(written, err)
    assert(closed, close_err)
    assert(os.rename(tmp, path))
  end

  function M.start()
    reaper.RecursiveCreateDirectory(root, 0)
    os.remove(active)
    publish(active, session)
  end

  function M.current()
    local f = io.open(active, "rb")
    if not f then return false end
    local value = f:read(64)
    f:close()
    return value == session
  end

  function M.finish()
    if M.current() then os.remove(active) end
  end

  function M.receive()
    local f = io.open(inbox, "rb")
    if not f then return end
    local data = f:read(32769)
    f:close()
    if not os.remove(inbox) then return end
    if data and #data <= 32768 then return data end
  end

  function M.respond(id, data)
    local path = root .. session .. "." .. id .. ".json"
    -- A duplicate can arrive before the first reply is collected. Preserve
    -- that outcome and avoid a fatal rename collision on Windows.
    local pending = io.open(path, "rb")
    if pending then pending:close() return end
    publish(path, data)
  end

  return M
end
