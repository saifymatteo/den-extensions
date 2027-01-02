-- Reads the setting `idle_ask`, such as "claude-code=50, openai=25, router/gpt=25".
-- A name is a provider, or a provider with the start of a model. The longest name that fits counts.

local idle = {}

--- Returns a function that gives the minutes for a provider and a model (0: never ask), and a text about the first
--- wrong entry, or nil. The other entries still count.
function idle.parse(text)
  local minutes_of, problem = {}, nil
  for entry in text:gmatch("[^,]+") do
    local name, minutes = entry:match("^%s*([^%s=]+)%s*=%s*(%d+)%s*$")
    if name then
      -- With the "/", `openai` does not fit the provider `openai-eu`.
      minutes_of[name:find("/", 1, true) and name or name .. "/"] = tonumber(minutes)
    elseif entry:find("%S") and not problem then
      problem = ('idle_ask: cannot read "%s"; write <provider>=<minutes>, as in claude-code=50'):format(entry:match("^%s*(.-)%s*$"))
    end
  end

  local function minutes_for(provider, model)
    local full, longest = (provider or "") .. "/" .. (model or ""), ""
    for name in pairs(minutes_of) do
      if #name > #longest and full:sub(1, #name) == name then longest = name end
    end
    return minutes_of[longest] or 0
  end
  return minutes_for, problem
end

return idle
