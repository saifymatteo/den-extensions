-- Finds the minutes in the setting `idle_ask`, such as {["claude-code"] = 50, openai = 25, ["router/gpt"] = 25}.
-- A name is a provider, or a provider with the start of a model. The longest name that fits counts.

local idle = {}

--- The minutes for a provider and a model. 0: never ask.
function idle.minutes(setting, provider, model)
  local full = (provider or "") .. "/" .. (model or "")
  local longest, minutes = 0, 0
  for name, number in pairs(setting) do
    -- With the "/", `openai` does not fit the provider `openai-eu`.
    local start = name:find("/", 1, true) and name or name .. "/"
    if #start > longest and full:sub(1, #start) == start then longest, minutes = #start, number end
  end
  return minutes
end

return idle
