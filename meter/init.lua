-- `meter`: the widget Context shows how full the context window is.
-- It has the colors and limits of the footer meter, which it replaces: orange from 50 %, red from 70 %.
-- A headless run has no widgets.

local function tokens(n)
  if n >= 1000000 then return string.format("%.1fM", n / 1000000) end
  if n >= 1000 and n < 10000 then return string.format("%.1fk", n / 1000) end
  if n >= 1000 then return string.format("%.0fk", n / 1000) end
  return tostring(n)
end

local interactive = false
den.on("session_start", function(event) interactive = event.interactive end)

-- It comes after each session_start too.
den.on("meter", function(event)
  if not interactive then return end
  local widget = { title = "Context", replaces = "meter", rows = {} }
  -- Before the first provider the size is not known.
  if event.limit > 0 then
    local share = event.used / event.limit
    local percent = string.format("%.0f%%", share * 100)
    widget.color = share >= 0.7 and "bad" or share >= 0.5 and "warning" or "info"
    widget.count, widget.summary = percent, percent .. " context"
    widget.rows[1] = { bar = math.min(share, 1), color = widget.color,
      values = { tokens(event.used) .. " of " .. tokens(event.limit) } }
  end
  den.ui.widget("context", widget)
end)
