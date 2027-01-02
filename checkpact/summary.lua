-- Builds the summary of a compaction from the messages that it replaces, without a model.
-- The sections and what goes into them follow pi-vcc and pi-blackhole (see THIRD_PARTY.md).
--
-- A state is what one compaction knows:
--   {count, goal, state, next, decisions, prompts, changed, read, commits, errors, recent, reply, prompt, earlier, said, asked}
-- The next compaction goes on from it, so nothing has to be read out of an old summary.

local cut = require("den.text")

local summary = {}

local NAME = "checkpact"
local PREFIX = "Summary of the earlier conversation:"
local TITLE = "[checkpact %d]"

--- The prompts that ask for a checkpoint after a turn: the user is away, or typed `/checkpoint`. Both start with
--- ASK_START, because the summary must not count them as the work of the user.
local ASK_START = "This is an automatic message of den: "
local ASK_REST = " Call only `checkpoint`. Put any open question for the user into `next`. "
  .. "Then reply only: \"Checkpoint saved. Type `/compact` before you go on.\""

summary.IDLE_ASK = ASK_START .. "the user is away." .. ASK_REST
summary.USER_ASK = ASK_START .. "the user stops here, and goes on later." .. ASK_REST

--- Whether `text` is one of these prompts.
function summary.is_ask(text) return text:sub(1, #ASK_START) == ASK_START end

-- The most that stays of each part: characters, or items of a list.
local MAX = { goal = 2000, state = 8000, next = 4000, decision = 500, prompt_in_list = 400, line = 240, command = 100, key = 2000, recent = 10000,
  reply = 8000, prompt = 12000, earlier = 8000 }
local ITEMS = { decisions = 30, prompts = 15, changed = 40, read = 15, commits = 10, errors = 5, recent = 80 }

---------------------------------------------------------------- text

local function trim(text) return (text:gsub("^%s+", ""):gsub("%s+$", "")) end

local function clip(text, max)
  text = trim(text)
  if #text <= max then return text end
  return cut.head(text, max) .. " […]"
end

-- Cuts the middle: a long reply often ends with the plan or the question that the next prompt answers.
local function clip_middle(text, max)
  text = trim(text)
  if #text <= max then return text end
  return cut.head(text, max // 3) .. "\n[…]\n" .. cut.tail(text, max - max // 3)
end

local function one_line(text, max) return clip(text:gsub("%s+", " "), max) end

-- The instructions of a skill are long, and its file still has them.
local function without_skills(text)
  return (text:gsub('<skill name="([^"]*)".-</skill>', "[skill %1]"))
end

---------------------------------------------------------------- messages

--- A rough number of tokens: one for 4 characters.
function summary.tokens(message)
  local size = 0
  for _, block in ipairs(message.content) do
    size = size + #(block.text or block.content or "")
    if block.input then size = size + #den.json.encode(block.input) end
  end
  return size // 4
end

local function asks_for_checkpoint(message)
  local first = message.role == "user" and message.content[1]
  return first and first.text and summary.is_ask(first.text)
end

-- What the user wrote in a message, or nil: not the text of extensions, nor a summary.
local function prompt_of(message)
  if message.role ~= "user" or asks_for_checkpoint(message) then return end
  local parts = {}
  for _, block in ipairs(message.content) do
    if block.type == "text" and not block.extension and block.text:sub(1, #PREFIX) ~= PREFIX then
      parts[#parts + 1] = block.text
    end
  end
  local text = trim(table.concat(parts, "\n\n"))
  return text ~= "" and text or nil
end

--- The text of a summary of den or of this extension, or nil.
function summary.is_summary(message)
  local first = message and message.role == "user" and message.content[1]
  if first and first.text and first.text:sub(1, #PREFIX) == PREFIX then return trim(first.text:sub(#PREFIX + 1)) end
end

--- Places in `messages`: `prompt`, the last one of the user (1 without one); `ask`, the message that asks for a
--- checkpoint; `checkpoint`, the message after the last one.
function summary.landmarks(messages)
  local found = { prompt = 1 }
  for i, message in ipairs(messages) do
    if prompt_of(message) then found.prompt = i end
    for _, block in ipairs(message.content) do
      if block.extension == NAME then found.ask = i end
      if block.type == "tool_call" and block.name == "checkpoint" then
        local results = messages[i + 1]
        for _, result in ipairs(results and results.role == "tool" and results.content or {}) do
          if result.id == block.id and not result.is_error then found.checkpoint = i + 2 end
        end
      end
    end
  end
  return found
end

---------------------------------------------------------------- collecting

-- Adds `item` at the end of `list`; the same item before it goes away.
local function add(list, item)
  for i, other in ipairs(list) do
    if other == item then
      table.remove(list, i)
      break
    end
  end
  list[#list + 1] = item
end

local function keep_last(list, max)
  while #list > max do table.remove(list, 1) end
end

-- A prompt list keeps its first item: it often has the task.
local function keep_first_and_last(list, max)
  while #list > max do table.remove(list, 2) end
end

-- What a call works on: a path, a command or a query.
local function target(call)
  local input = type(call.input) == "table" and call.input or {}
  for _, key in ipairs({ "path", "command", "query", "url", "task", "action" }) do
    if type(input[key]) == "string" then return input[key] end
  end
  return ""
end

local function add_result(state, call, result)
  local what = target(call)
  local key = one_line(call.name .. " " .. what, MAX.key)
  for i = #state.errors, 1, -1 do
    if state.errors[i].key == key then table.remove(state.errors, i) end
  end
  if result.is_error then
    -- The end of the output of a command has the cause more often than its start.
    local output = trim(result.content)
    local text = call.name == "bash" and cut.tail(output, MAX.line) or output
    state.errors[#state.errors + 1] = { key = key, text = one_line(text, MAX.line) }
    state.recent[#state.recent + 1] = "  failed: " .. one_line(text, MAX.line)
    return
  end
  if call.name == "edit" or call.name == "write" then add(state.changed, what) end
  if call.name == "read" then add(state.read, what) end
  if call.name == "bash" and what:find("git.*commit") then
    -- Such as "[main 1a2b3c4] fix: the footer" or "[main (root-commit) 1a2b3c4] first".
    for hash, title in result.content:gmatch("%[[^%]\n]-(%x%x%x%x%x%x%x+)%] ([^\n]+)") do
      add(state.commits, hash .. " " .. one_line(title, MAX.line))
    end
  end
end

-- A model sometimes gives a text in place of a list of one.
local function list(value)
  if type(value) == "string" and value:find("%S") then return { value } end
  return type(value) == "table" and value or {}
end

local function add_checkpoint(state, input)
  state.goal, state.state, state.next = input.goal, input.state, {}
  -- The checkpoint covers the steps and errors before it. Without one, they are the only record.
  state.recent, state.errors = {}, {}
  for _, step in ipairs(list(input.next)) do state.next[#state.next + 1] = tostring(step) end
  for _, decision in ipairs(list(input.decisions)) do
    add(state.decisions, clip(tostring(decision), MAX.decision))
  end
end

-- A copy, because the state of an earlier compaction must stay as it was for /tree.
local function copy(value)
  if type(value) ~= "table" then return value end
  local result = {}
  for key, item in pairs(value) do result[key] = copy(item) end
  return result
end

-- The state to go on from: the one of the summary at the start of `messages`, if it is ours.
local function start_state(messages, states)
  local text = summary.is_summary(messages[1])
  local count = text and tonumber(text:match("^%[checkpact (%d+)%]"))
  local state
  for i = #states, 1, -1 do
    if count and states[i].count == count then
      state = copy(states[i])
      break
    end
  end
  state = state or { count = count or 0, earlier = text }
  -- An empty list comes back from the session file as an empty object, which is the same in Lua.
  for _, name in ipairs({ "next", "decisions", "prompts", "changed", "read", "commits", "errors", "recent" }) do
    state[name] = state[name] or {}
  end
  state.count = state.count + 1
  return state, text and 2 or 1
end

--- The state after a compaction of the messages before number `keep`. `states` are those of earlier compactions.
--- Nil when there is nothing but an earlier summary.
function summary.collect(messages, keep, states)
  local state, from = start_state(messages, states)
  if from >= keep then return end
  local said -- The last text of the model in the current turn.
  -- `state.asked`: the model answers den, not the user. The reply before that is the one that the user will answer.
  for i = from, keep - 1 do
    local message = messages[i]
    local prompt = prompt_of(message)
    if asks_for_checkpoint(message) then
      said = said or state.said
      state.reply, state.prompt, state.asked = said or state.reply, nil, true
    elseif prompt then
      state.reply, state.prompt, state.asked, said = said or state.said, prompt, nil, nil
      state.prompts[#state.prompts + 1] = one_line(without_skills(prompt), MAX.prompt_in_list)
      state.recent[#state.recent + 1] = "user: " .. one_line(without_skills(prompt), MAX.line)
    end
    for _, block in ipairs(message.role == "assistant" and message.content or {}) do
      if block.type == "text" and block.text:find("%S") then
        if not state.asked then
          said = block.text
          state.recent[#state.recent + 1] = "you: " .. one_line(block.text, MAX.line)
        end
      elseif block.type == "tool_call" and block.name ~= "checkpoint" and block.name ~= "recall" then
        state.recent[#state.recent + 1] = "- " .. block.name .. " " .. one_line(target(block), MAX.line)
      end
    end
    if message.role == "tool" then
      local calls = {}
      for _, block in ipairs(messages[i - 1] and messages[i - 1].content or {}) do
        if block.type == "tool_call" then calls[block.id] = block end
      end
      for _, result in ipairs(message.content) do
        local call = calls[result.id]
        if call and call.name == "checkpoint" then
          if not result.is_error then add_checkpoint(state, call.input) end
        elseif call and call.name ~= "recall" then
          add_result(state, call, result)
        end
      end
    end
  end
  -- The prompt that the model works on stays in the context, or the summary has it in full.
  for i = keep, #messages do
    if prompt_of(messages[i]) then
      state.reply, state.prompt = said or state.said or state.reply, nil
      break
    end
  end
  state.said = said or state.said

  for _, path in ipairs(state.changed) do
    for i = #state.read, 1, -1 do
      if state.read[i] == path then table.remove(state.read, i) end
    end
  end
  keep_first_and_last(state.prompts, ITEMS.prompts)
  for _, name in ipairs({ "decisions", "changed", "read", "commits", "errors", "recent" }) do
    keep_last(state[name], ITEMS[name])
  end
  return state
end

---------------------------------------------------------------- the text

-- The last lines of `lines` that have room in `max` characters.
local function last_lines(lines, max)
  local first, size = #lines + 1, 0
  while first > 1 and size + #lines[first - 1] < max do
    first = first - 1
    size = size + #lines[first] + 1
  end
  return table.concat(lines, "\n", first)
end

local function bullets(items, format)
  local lines = {}
  for i, item in ipairs(items) do lines[i] = "- " .. (format and format(item) or item) end
  return table.concat(lines, "\n")
end

--- The summary for the model. `scale`, from 0 to 1, shortens the long texts for a small context.
function summary.render(state, scale)
  local parts = { TITLE:format(state.count)
    .. " den replaced the messages before this point. `recall` finds their full text in the session." }
  local function section(title, text)
    if text and text ~= "" then parts[#parts + 1] = "## " .. title .. "\n\n" .. text end
  end
  local function long(text, max) return text and clip(text, math.floor(max * scale)) end

  section("Earlier summary", long(state.earlier, MAX.earlier))
  section("Prompts of the user, oldest first", bullets(state.prompts))
  if state.goal then
    section("Your checkpoint: goal", long(state.goal, MAX.goal))
    section("Your checkpoint: state", long(state.state, MAX.state))
    section("Your checkpoint: next steps", long(bullets(state.next), MAX.next))
  end
  section("Decisions", bullets(state.decisions))
  section("Changed files", bullets(state.changed))
  section("Read files", table.concat(state.read, ", "))
  section("Commits", bullets(state.commits))
  section("Errors without a later success", bullets(state.errors, function(e) return clip(e.key, MAX.command) .. ": " .. e.text end))
  section("What happened last", last_lines(state.recent, math.floor(MAX.recent * scale)))
  section("Your reply before the current prompt", state.reply and clip_middle(state.reply, math.floor(MAX.reply * scale)))
  if state.prompt then
    section("The current prompt", long(without_skills(state.prompt), MAX.prompt))
    parts[#parts + 1] = "You are in the middle of the work on the current prompt. Go on with it."
  end
  return table.concat(parts, "\n\n")
end

return summary
