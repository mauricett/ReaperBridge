-- Seconds, or one-based bar:beat with a fractional beat. Resolve at dispatch.
local function position(p, text)
  assert(text:sub(-1) ~= ".", "Invalid position")
  local bar, beat = text:match("^([1-9]%d*):(%d+%.?%d*)$")
  if bar then
    bar, beat = tonumber(bar), tonumber(beat)
    assert(bar >= 1 and bar <= 1000000 and beat >= 1 and beat <= 1024,
           "Invalid bar or beat")
    local t = reaper.TimeMap2_beatsToTime(p, beat - 1, bar - 1)
    local next_bar = reaper.TimeMap2_beatsToTime(p, 0, bar)
    assert(t >= 0 and t < next_bar, "Beat outside bar")
    return t
  end
  local t = text:match("^%d+%.?%d*$") and tonumber(text)
  assert(t and t >= 0 and t <= 31536000, "Invalid seconds")
  return t
end

return position
