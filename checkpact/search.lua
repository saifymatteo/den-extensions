-- Reads and searches the entries of a session file for the tool `recall`.

local cut = require("den.text")

local search = {}

-- Bytes: of a found entry on each side of the match, of an entry in short, and of one in full.
local SNIPPET, SHORT, FULL = 120, 300, 30000
local MAX_HITS = 50

local function text_of(entry)
  local data = entry.data
  if entry.type == "user" then return "user", data.text end
  if entry.type == "assistant" then return "assistant", data.text end
  if entry.type == "tool_call" then return "call of " .. tostring(data.name), den.json.encode(data.input) end
  if entry.type == "tool_result" then return "result", data.content end
end

--- The entries with text on the current branch, oldest first: {id, kind, text}.
--- Calls of `recall` and their results are left out, or a search would find earlier searches.
function search.entries(file)
  local by_id, last = {}, nil
  for line in file:gmatch("[^\r\n]+") do
    local ok, entry = pcall(den.json.decode, line)
    if ok and type(entry) == "table" and entry.id and type(entry.data) == "table" then
      local kind, text = text_of(entry)
      local call = (entry.type == "tool_call" or entry.type == "tool_result") and entry.data.id
      by_id[entry.id] = { id = entry.id, parent = entry.parent, kind = kind, text = text, call = call, name = entry.data.name }
      last = entry.id
    end
  end
  local path = {}
  while last and by_id[last] do
    path[#path + 1] = by_id[last]
    last = by_id[last].parent
  end
  local entries, names = {}, {}
  for i = #path, 1, -1 do
    local entry = path[i]
    if entry.kind and entry.call then
      if entry.kind == "result" then
        entry.kind = "result of " .. tostring(names[entry.call])
      else
        names[entry.call] = entry.name
      end
    end
    local own = entry.call and names[entry.call] == "recall"
    if entry.kind and not own and type(entry.text) == "string" and entry.text:find("%S") then entries[#entries + 1] = entry end
  end
  return entries
end

local function line(entry, text) return ("[%s] %s: %s"):format(entry.id, entry.kind, (text:gsub("%s+", " "))) end

-- The part of `text` around byte `at`.
local function snippet(text, at)
  local before = cut.tail(text:sub(1, at - 1), SNIPPET)
  local after = cut.head(text:sub(at), 2 * SNIPPET)
  return (#before < at - 1 and "…" or "") .. before .. after .. (at + #after <= #text and "…" or "")
end

--- The newest entries that have all words of `query`.
function search.find(entries, query, limit)
  local words = {}
  for word in query:lower():gmatch("%S+") do words[#words + 1] = word end
  limit = math.max(1, math.min(limit, MAX_HITS))
  local hits, more = {}, 0
  for i = #entries, 1, -1 do
    local text, first = entries[i].text:lower(), nil
    for _, word in ipairs(words) do
      local at = text:find(word, 1, true)
      if not at then
        first = nil
        break
      end
      first = first or at
    end
    if first and #hits < limit then
      hits[#hits + 1] = line(entries[i], snippet(entries[i].text, first))
    elseif first then
      more = more + 1
    end
  end
  if #hits == 0 then return "No entry has all of these words. Try fewer or other words." end
  if more > 0 then hits[#hits + 1] = ("%d older entries match too. Add a word, or raise limit."):format(more) end
  return table.concat(hits, "\n")
end

--- The entry `id` in full, with `around` entries before and after it in short.
function search.open(entries, id, around)
  for i, entry in ipairs(entries) do
    if entry.id == id then
      around = math.max(0, math.min(around, MAX_HITS))
      local lines = {}
      for j = math.max(1, i - around), math.min(#entries, i + around) do
        if j ~= i then
          lines[#lines + 1] = line(entries[j], cut.head(entries[j].text, SHORT))
        else
          local text = cut.head(entry.text, FULL)
          if #text < #entry.text then text = text .. ("\n[%d more bytes]"):format(#entry.text - #text) end
          lines[#lines + 1] = ("[%s] %s:\n%s"):format(entry.id, entry.kind, text)
        end
      end
      return table.concat(lines, "\n")
    end
  end
  error("recall: no entry " .. id .. " on this branch of the session", 0)
end

return search
