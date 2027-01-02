-- `checkpact`: compacts a session without a summary by the model.
--   1. At 90 % of den's limit `compact_at`, a message asks the model for a checkpoint (the tool `checkpoint`).
--      The user sees it in the transcript.
--   2. At the limit, den replaces all up to that checkpoint with a summary that summary.lua builds from the messages.
--      What came after the checkpoint stays as it is.
--   3. When one step jumps over the limit before the model was asked, the compaction waits for one reply.
--      Without a checkpoint after that, it keeps the last prompt, or the last steps of a long turn.
--   4. The tool `recall` finds what the summary leaves out, in the session file.
--   5. When the user is away for the time in `idle_ask`, a prompt asks for a checkpoint while the prompt cache is still warm.
--      `/compact` needs no model, so the user can then go on with a short context, also after the cache is gone.
--      `/checkpoint` sends the same prompt at once.

local summary = require("summary")
local search = require("search")

local ASK = "The context is almost full, and den will compact it soon. Finish the small step that you are at. Then call "
  .. "the tool `checkpoint`, before you start anything else, and go on with your work."

-- Without a checkpoint, a turn longer than this part of the limit is cut inside, and this part of its end stays.
local LONG_TURN, KEEP_OF_TURN = 0.5, 0.2

local MINUTE = 60 * 1000
-- A request that comes later than this after its time does not go out: the computer slept, and the cache can be gone.
local MAX_LATE = 5 * MINUTE
-- A smaller context costs little to send again.
local MIN_IDLE_TOKENS = 30000

local ask_at = den.setting("ask_at") / 100
local idle_times, idle_problem = require("idle").parse(den.setting("idle_ask"))
local session_file
-- What each compaction on this branch of the session knew, oldest first.
local states = {}
local compact_at

local interactive, provider, model
local used = 0
-- Goes up when something happens, so that a timer that started before does nothing.
local activity = 0
-- Whether the model wrote a checkpoint, or was asked for one after the turn, since the last prompt of the user.
local noted = false

local function open(event)
  states = event.records
  activity = activity + 1
end

den.on("session_start", function(event)
  interactive, provider, model = event.interactive, event.provider, event.model
  session_file = event.data_dir .. "/sessions/" .. event.session_id .. ".jsonl"
  open(event)
  -- Not while loading: the compaction must work with a mistake in this setting too.
  if idle_problem then error(idle_problem, 0) end
end)
den.on("branch", function(event)
  session_file = session_file:match("^(.*)/") .. "/" .. event.session_id .. ".jsonl"
  open(event)
end)

---------------------------------------------------------------- the checkpoint

local function text_field(description) return { type = "string", description = description } end
local function list_field(description) return { type = "array", items = { type = "string" }, description = description } end

den.tool({
  name = "checkpoint",
  description = "Notes where your work stands. A compaction of the context then starts from it, and you lose the "
    .. "messages before it. Call it when den asks for it, or when the user does. Write what you need to go on "
    .. "without those messages. den itself keeps the prompts of the user, changed files and commits.",
  parameters = {
    type = "object",
    properties = {
      goal = text_field("What the user wants in the end, with the limits they set"),
      state = text_field("What is done, what works, what you found out: paths, names, numbers and causes"),
      decisions = list_field("Decisions so far, each with its reason; rejected options too. Earlier ones stay, so give only new ones"),
      next = list_field("The next steps, in order"),
    },
    required = { "goal", "state", "next" },
  },
  run = function(input)
    for _, field in ipairs({ "goal", "state" }) do
      if type(input[field]) ~= "string" or not input[field]:find("%S") then error("checkpoint: " .. field .. " is required", 0) end
    end
    if input.next == nil then error("checkpoint: next is required", 0) end
    noted = true
    return "The checkpoint is saved. Go on with your work."
  end,
})

den.on("before_reply", function(event)
  activity = activity + 1
  compact_at = event.compact_at
  -- den knows no size of the context for some providers, and does not compact on its own then.
  if compact_at > 0 and #event.sent == 0 and event.used >= compact_at * ask_at then
    local percent = math.floor(event.used / compact_at * 100)
    return { message = ASK, label = ("checkpact asks for a checkpoint: %d %% of the compaction limit"):format(percent) }
  end
end)

---------------------------------------------------------------- the checkpoint after a turn

den.command("checkpoint", function()
  den.prompt(summary.USER_ASK, { label = "checkpact asks for a checkpoint, because you typed /checkpoint" })
end, { description = "Notes where the work stands, so that you can stop, and /compact when you come back" })

den.on("model", function(event) provider, model = event.provider, event.model end)
den.on("meter", function(event) used = event.used end)

den.on("prompt", function(event)
  activity = activity + 1
  noted = summary.is_ask(event.text)
end)

den.on("stop", function(event)
  local minutes = idle_times(provider, model)
  if minutes == 0 or not interactive or event.error then return end
  local idle_time, before, start = minutes * MINUTE, activity, den.now()
  local from, with = provider, model
  den.task(function()
    den.sleep(idle_time)
    if activity ~= before or noted or used < MIN_IDLE_TOKENS then return end
    -- Another model has none of this in its cache.
    if provider ~= from or model ~= with then return end
    -- The timer stands still while the computer sleeps, but the cache does not.
    if den.now() - start > idle_time + MAX_LATE then return end
    den.prompt(summary.IDLE_ASK, { label = "checkpact asks for a checkpoint, because you are away" })
  end)
end)

---------------------------------------------------------------- the compaction

-- The number of the first message that stays when there is no checkpoint to start from.
local function cut_without_checkpoint(messages, prompt, limit)
  local function size(from)
    local sum = 0
    for i = from, #messages do sum = sum + summary.tokens(messages[i]) end
    return sum
  end
  if prompt > (summary.is_summary(messages[1]) and 2 or 1) and size(prompt) <= limit * LONG_TURN then return prompt end
  local keep, kept = #messages + 1, 0
  for i = #messages, prompt + 1, -1 do
    kept = kept + summary.tokens(messages[i])
    -- The last step always stays: without it, the model would do it again.
    if kept > limit * KEEP_OF_TURN and keep <= #messages then break end
    if messages[i].role == "assistant" then keep = i end
  end
  return keep
end

den.on("before_compact", function(event)
  activity = activity + 1
  local messages = event.messages
  local found = summary.landmarks(messages)
  local limit = compact_at or event.limit * 0.8
  if limit <= 0 then limit = 100000 end
  local keep
  if event.manual then
    -- The user asked at the end of a turn: that turn stays, or what came after a checkpoint in it.
    keep = math.max(found.prompt, found.checkpoint or 1)
  elseif found.checkpoint and found.checkpoint > (found.ask or 0) then
    keep = found.checkpoint
  elseif found.ask == #messages then
    return false -- The model was asked just now.
  else
    keep = cut_without_checkpoint(messages, found.prompt, limit)
  end
  if keep <= 1 then return end

  local state = summary.collect(messages, keep, states)
  -- Nothing but an earlier summary goes away.
  if not state then return { keep = keep } end
  local text = summary.render(state, math.max(0.1, math.min(1, limit / 100000)))
  den.record(state)
  states[#states + 1] = state
  return { summary = text, keep = keep }
end)

---------------------------------------------------------------- recall

den.tool({
  name = "recall",
  description = "Finds text in this session, also in messages that a compaction took away: prompts, replies, tool "
    .. "calls and their output. Search with `query`, then read one entry in full with `id`.",
  parameters = {
    type = "object",
    properties = {
      query = text_field("Words that an entry must all contain, such as a file name or a part of an error"),
      id = text_field("The id of an entry, from a search"),
      around = { type = "integer", description = "With id: also show this many entries before and after it, in short (default 0)" },
      limit = { type = "integer", description = "With query: most entries to show, the newest first (default 10)" },
    },
  },
  run = function(input)
    local ok, text = pcall(den.fs.read, session_file)
    if not ok then error("recall: cannot read the session file " .. session_file, 0) end
    local entries = search.entries(text)
    if type(input.id) == "string" and input.id ~= "" then
      return search.open(entries, input.id, tonumber(input.around) or 0)
    end
    if type(input.query) ~= "string" or not input.query:find("%S") then error("recall: give a query or an id", 0) end
    return search.find(entries, input.query, tonumber(input.limit) or 10)
  end,
})
