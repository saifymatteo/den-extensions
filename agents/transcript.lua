-- Reads what a subagent did from its session file: one JSON entry per line, {type, data}.
local cut = require("den.text")

local transcript = {}

-- What a tool call is about, in one short line.
local function summary(call)
  local input = call.input or {}
  local text = input.command or input.path
  if type(text) ~= "string" then text = den.json.encode(input) end
  return call.name .. ": " .. cut.chars(text:gsub("%s+", " "), 80)
end

-- The lines of the entries of one type, oldest first; none when the file is missing.
local function lines_of(path, wanted)
  local found, text = pcall(den.fs.read, path)
  local lines = {}
  for line in (found and text or ""):gmatch("[^\n]+") do
    -- The type of the entry comes before its data.
    if line:match('"type":"([%w_]+)"') == wanted then lines[#lines + 1] = line end
  end
  return lines
end

--- The last `count` tool calls, oldest first, each as one line.
function transcript.last_calls(path, count)
  local lines, calls = lines_of(path, "tool_call"), {}
  for i = math.max(1, #lines - count + 1), #lines do
    local ok, entry = pcall(den.json.decode, lines[i])
    if ok then calls[#calls + 1] = summary(entry.data) end
  end
  return calls
end

--- The last text of the model, "" when it wrote none.
function transcript.last_text(path)
  local lines = lines_of(path, "assistant")
  for i = #lines, 1, -1 do
    local ok, entry = pcall(den.json.decode, lines[i])
    if ok and entry.data.text:match("%S") then return entry.data.text end
  end
  return ""
end

return transcript
