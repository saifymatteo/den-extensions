-- The side of the subagent: it reports its progress and keeps to its turn budget.
-- `den -p` writes a status item to stderr as "den: <id>: <text>", at once. The den that started it reads that.
-- That den writes the budget into `budget_file`. It can raise the budget while the subagent works.

local child = {}

child.status_id = "agents/progress"
-- Turns after the budget: from then on no tool runs, and later the den that started it kills the subagent.
child.block_after, child.kill_after = 5, 10

local wrap_up = "Your turn budget of %d turns is used up. Stop now: finish only what would be broken otherwise, and write your "
  .. "final report. Say what is done and what is not. After " .. child.block_after .. " more turns no tool works."
local goes_on = "Your turn budget is now %d turns, so you need not stop yet. Go on with the task."
local blocked = "the turn budget is used up, so no tool works any more; write your final report now"

-- How long a command of `bash` may take, in seconds: without a timeout of its own, and at most.
local default_bash, max_bash = 120, 3600

function child.run(budget_file)
  local budget
  -- `wait` is how long the running tool may be silent, in milliseconds. `count` makes each text a new one: den does not
  -- repeat a status.
  local state = { count = 0, turn = 0, used = 0, limit = 0, wait = 0 }
  local sent = 0

  local function send()
    state.count, sent = state.count + 1, den.now()
    den.ui.status(child.status_id, den.json.encode(state))
  end

  den.on("session_start", function(event) state.session = event.session_id end)

  den.on("before_reply", function(event)
    local read, text = pcall(den.fs.read, budget_file)
    budget = read and math.tointeger(tonumber(text)) or budget
    local is_over = budget and state.turn >= budget
    local wraps_up = is_over and not state.wrapped
    -- It was extended in the moment in which it got the message to stop.
    local may_go_on = state.wrapped and not is_over
    state.turn, state.used, state.limit = state.turn + 1, event.used, event.limit
    state.wrapped = is_over or false
    send()
    if wraps_up then return { message = wrap_up:format(budget), label = "turn budget" } end
    if may_go_on then return { message = goes_on:format(budget), label = "turn budget" } end
  end)

  den.on("meter", function(event)
    if state.turn == 0 then return end
    state.used, state.limit = event.used, event.limit
    send()
  end)

  den.on("tool_call", function(event)
    if budget and state.wrapped and state.turn > budget + child.block_after then return { block = blocked } end
    local timeout = event.name == "bash" and not event.input.background
      and (tonumber(event.input.timeout) or default_bash)
    state.wait = timeout and math.floor(math.min(timeout, max_bash) * 1000) or 0
    send()
  end)
  den.on("tool_output", function()
    if den.now() - sent > 10000 then send() end
  end)
  den.on("tool_result", function()
    state.wait = 0
    send()
  end)
end

-- The progress in a line of stderr, or nil for any other line.
function child.progress(line)
  local prefix = "den: " .. child.status_id .. ": "
  if line:sub(1, #prefix) ~= prefix then return nil end
  local ok, state = pcall(den.json.decode, line:sub(#prefix + 1))
  return ok and type(state) == "table" and state or nil
end

return child
