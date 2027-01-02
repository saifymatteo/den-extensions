-- `agents`: the `delegate` tool runs a subagent as a den process of its own,
-- `den -p`, with its own context (den's docs/adr/0011-subagents.md). In the TUI the call returns at once, and a prompt
-- brings the report; a headless run waits for it.
-- An agent is <name>.md: frontmatter (name, description, tools, model, thinking, maxTurns), then its
-- instructions. The place is ~/.den/agents (den's docs/adr/0023-no-files-of-other-harnesses.md). The files are
-- read once per load; /reload reads them again.
-- $DEN_BIN replaces the den binary.

local child = require("child")

-- A subagent loads this extension too, but only to report its progress: it cannot delegate.
local budget_file = den.env("DEN_SUBAGENT")
if budget_file then
  child.run(budget_file)
  return
end

local agent_files = require("agent_files")
local cut = require("den.text")
local join = require("den.paths").join
local transcript = require("transcript")
local max_report = 50 * 1024
local max_queued = 32

local parallel, default_turns = den.setting("parallel"), den.setting("turns")
local off = agent_files.names_in(den.setting("off"))
-- $DEN_AGENTS_STALL_MS is for the tests: the setting counts in minutes.
local stall_ms = tonumber(den.env("DEN_AGENTS_STALL_MS")) or den.setting("stall") * 60000

local agents, by_name = agent_files.load()
local function budget_of(agent) return agent.max_turns or default_turns end
-- At 80 % of its budget, the model hears of a run.
local function notice_turn(budget) return budget * 8 // 10 end

local function first_line(text) return text:match("^%s*([^\r\n]*)") end

---------------------------------------------------------------- runs

local session, interactive, data_dir
local current = {} -- provider, model and level of this session
-- The runs of this session by number. Each resume makes a new table for the same number. A run is:
--   id, agent, task, cwd, and owner: the session that started it
--   state: "queued", "runs", "done", "failed" or "stopped"
--   child: the id of its own session, from its first sign of life on
--   started, ended; seconds: how long it took, for a run of an earlier den
--   proc; busy: its process may still go on, also after a stop; exited: its process is over
--   base_budget, budget, budget_file; notice_at: after which turn the model hears of it
--   latest: what the subagent sent and nobody handled yet; heard: whether there was output; active: when that was
--   progress: the last state that the subagent sent (see child.lua)
--   killed: why den ended it; report; verdict
--   unheard: why it ended without a report, until the model knows
local runs, last_run = {}, 0

-- The runs for which `want` is true, or all, by number.
local function list(want)
  local found = {}
  for id = 1, last_run do
    local run = runs[id]
    if run and (not want or want(run)) then found[#found + 1] = run end
  end
  return found
end
local function goes_on(run) return run.state == "runs" or run.state == "queued" end
local function is_busy(run) return run.busy end

local function remember_model(event)
  current = { provider = event.provider, model = event.model, level = event.level }
end

local function name_of(run) return run.agent .. " " .. run.id end

local function log_of(run)
  return join(data_dir, "sessions", "agents", run.child .. ".jsonl")
end

-- The turns that the subagent finished.
local function turns_done(run) return run.progress and math.max(run.progress.turn - 1, 0) or 0 end

-- The records let a later den show and resume the run. The first one comes when the run is taken in.
local function record(run)
  den.record({ run = run.id, owner = run.owner, agent = run.agent, task = run.task, cwd = run.cwd, child = run.child,
    state = run.state, seconds = run.seconds or run.ended and run.started and (run.ended - run.started) // 1000,
    verdict = run.verdict, unheard = run.unheard })
end

local function restore(records)
  runs, last_run = {}, 0
  for _, data in ipairs(records) do
    local id = math.tointeger(data.run)
    local known = runs[id]
    -- A run that ends while the user changes the session can leave its last record in the wrong one. There it has
    -- no first record.
    if data.state == "queued" or known and known.owner == data.owner then
      runs[id] = { id = id, owner = data.owner, agent = data.agent, task = data.task, cwd = data.cwd, child = data.child,
        state = data.state, seconds = data.seconds, verdict = data.verdict, unheard = data.unheard }
      last_run = math.max(last_run, id)
    end
  end
  for _, run in ipairs(list(goes_on)) do
    run.state, run.unheard = "stopped", "den ended it"
  end
end

---------------------------------------------------------------- the screen

local looks = {
  queued = { mark = "◇", color = "dim", words = "waits for" },
  runs = { mark = "◆", color = "info", words = "runs for" },
  done = { mark = "✓", color = "good", words = "reported after" },
  failed = { mark = "✗", color = "bad", words = "failed after" },
  stopped = { mark = "■", color = "dim", words = "stopped after" },
}

-- Such as "reported after 12 s · question".
local function outcome(run)
  local words = looks[run.state].words
  local seconds = run.seconds or run.started and ((run.ended or den.now()) - run.started) // 1000
  local text = seconds and string.format("%s %d s", words, seconds) or words:match("^%S+")
  return run.verdict and text .. " · " .. run.verdict or text
end

local function tokens(n)
  if n >= 1000000 then return string.format("%.1fM", n / 1000000) end
  if n >= 1000 then return string.format("%.0fk", n / 1000) end
  return tostring(n)
end

-- Such as "turn 12/50 · 34k", with the colors of the widget Context. Nil before the first report of the subagent.
local function progress_values(run)
  local progress = run.progress
  if not progress or progress.turn == 0 then return nil end
  local share = progress.limit > 0 and progress.used / progress.limit or 0
  local color = share >= 0.7 and "bad" or share >= 0.5 and "warning" or "dim"
  return { string.format("turn %d/%d ·", progress.turn, run.budget), { text = tokens(progress.used), color = color } }
end

-- The sidebar is narrow, so the tasks stand only in /agents.
local function show_widget()
  local active = list(goes_on)
  local rows = {}
  for i, run in ipairs(active) do
    local look = looks[run.state]
    rows[i] = { mark = look.mark, color = look.color, label = name_of(run) }
    if run.state == "runs" then
      rows[i].values, rows[i].since = progress_values(run), run.started
    else
      rows[i].values = { "queued" }
    end
  end
  den.ui.widget("runs", { title = "Subagents", count = #rows, summary = #rows == 1 and "1 agent" or #rows .. " agents",
    replaces = "agents", rows = rows })
end

local function show_runs()
  show_widget()
  local names = {}
  for i, run in ipairs(list(goes_on)) do names[i] = name_of(run) end
  den.ui.status("agents", #names > 0 and "◆ " .. table.concat(names, ", ") or nil, { color = "info" })
  den.ui.list_changed("agents")
end

---------------------------------------------------------------- one run

local report_rule = [[# Your report

Start your final message with exactly one word on its own line, before any other part of the report:
- `done`: every part of the task is finished, and a check that you ran proves it. Name the check.
- `question`: you need a decision that the task leaves open. State it with your recommended answer.
- `blocked`: something outside the task stops you. Give the evidence and a recommendation.]]

local function verdict_in(report)
  local word = (report:match("^[#*_`>%s%-]*(%a+)") or ""):lower()
  return (word == "done" or word == "question" or word == "blocked") and word or nil
end

-- The task comes first: /resume names a session by the first line of its prompt.
local function prompt_of(run, agent)
  if run.child then
    return string.format("Reply from the main agent: %s\n\nYou have a new budget of %d turns, and your tools work again.\n\n%s",
      run.task, run.budget, report_rule)
  end
  local parts = { run.task:match("^%s*(.*)$") }
  if agent.instructions ~= "" then parts[2] = "# Your instructions\n\n" .. agent.instructions end
  parts[#parts + 1] = report_rule
  local prompt = table.concat(parts, "\n\n")
  -- The space keeps a task that starts with "/" from running as a command.
  return (prompt:sub(1, 1) == "/" and " " or "") .. prompt
end

local function argv(run, agent)
  local args = { "--data-dir", data_dir, "--session-dir", join(data_dir, "sessions", "agents"), "--cwd", run.cwd }
  local function flag(name, value)
    if value then args[#args + 1], args[#args + 2] = name, value end
  end
  for _, name in ipairs(off) do
    -- Without this extension, a subagent could not report its progress.
    if name ~= "agents" then flag("--disable", name) end
  end
  local provider, model = (agent.model or ""):match("^([^/]+)/(.+)$")
  flag("--provider", provider or current.provider)
  if provider then flag("--model", model) else flag("--model", agent.model or current.model) end
  flag("--level", agent.level or current.level)
  flag("--tools", agent.tools)
  if run.child then flag("--resume", run.child) else flag("--parent", session) end
  flag("--print", prompt_of(run, agent))
  return args
end

-- Ends the process of `run`, in a task of its own, because it waits for the exit.
local function kill(run)
  local proc = run.proc
  if proc then den.task(function() pcall(proc.kill, proc) end) end
end

local function kill_because(run, why)
  if run.killed or run.exited or run.state ~= "runs" then return end
  run.killed = why
  kill(run)
end

-- Tells the model that `run` nears its budget, so that it can extend it.
local function send_notice(run)
  local calls, text = transcript.last_calls(log_of(run), 5), transcript.last_text(log_of(run))
  -- It can end while den reads its session.
  if run.exited or run.state ~= "runs" then return end
  local head = string.format("%s nears its turn budget (%d/%d)", name_of(run), turns_done(run), run.budget)
  local parts = { string.format("%s after %d s. This is an automatic message.", head, (den.now() - run.started) // 1000) }
  if #calls > 0 then parts[#parts + 1] = "Its last tool calls:\n- " .. table.concat(calls, "\n- ") end
  if text ~= "" then parts[#parts + 1] = "The end of its latest text:\n" .. cut.tail(text, 400) end
  parts[#parts + 1] = string.format("If these calls show progress, such as edits, test runs or commits, call delegate with "
    .. "extend = %d and turns. If they repeat themselves, leave it: it writes its report after turn %d. Decide this yourself.", run.id, run.budget)
  den.prompt(table.concat(parts, "\n\n"), { label = head, session = run.owner })
end

-- Takes what the subagent sent since the last call.
local function take(run)
  if run.heard then run.heard, run.active = false, den.now() end
  local progress = run.latest
  if not progress then return end
  run.latest, run.progress = nil, progress
  if progress.session and not run.child then
    run.child = progress.session
    if run.state == "runs" then record(run) end
  end
  show_widget()
  if turns_done(run) >= run.budget + child.kill_after then
    kill_because(run, "it went on after its budget of " .. run.budget .. " turns")
  elseif interactive and not run.exited and run.notice_at and turns_done(run) >= run.notice_at then
    run.notice_at = nil
    if not progress.wrapped then send_notice(run) end
  end
end

-- Kills `run` when it did nothing for too long.
local function check_stall(run)
  -- bash ends a command at its timeout by itself; the 30 s are for what comes after it.
  local wait = run.progress and run.progress.wait > 0 and run.progress.wait + 30000 or 0
  local limit = math.max(stall_ms, wait)
  if den.now() - run.active > limit then
    kill_because(run, string.format("it did nothing for %d s", limit // 1000))
  end
end

-- Looks after `run` while it works.
local function follow(run)
  den.task(function()
    while run.busy and not run.exited do
      den.sleep(200)
      take(run)
      check_stall(run)
    end
  end)
end

-- Reads the output of `run` to its end: stdout, the rest of stderr and the exit.
-- den forgets a process that ends, with all output that nobody read. So no `den` function may run between two reads:
-- `follow` does the work.
local function collect(run)
  local out, err = {}, {}
  while true do
    local event = run.proc:read()
    if event.exit then return table.concat(out, "\n"), table.concat(err, "\n"), event end
    run.heard = true
    local progress = event.stream == "stderr" and child.progress(event.data)
    if progress then
      run.latest = progress
    else
      local lines = event.stream == "stderr" and err or out
      lines[#lines + 1] = event.data
    end
  end
end

-- Starts the process of `run` and waits for its end. Returns what `collect` does.
local function launch(run)
  local agent = by_name[run.agent]
  if not agent then error("there is no agent " .. run.agent .. " any more", 0) end
  run.budget = budget_of(agent)
  run.base_budget, run.notice_at = run.budget, notice_turn(run.budget)
  run.budget_file = den.fs.temp("run-" .. run.id .. ".txt", tostring(run.budget))
  run.proc = den.proc.spawn({ cmd = den.env("DEN_BIN") or den.executable(), args = argv(run, agent),
    env = { DEN_SUBAGENT = run.budget_file }, lines = true, background = interactive })
  -- It was stopped while it started.
  if run.state ~= "runs" then kill(run) end
  run.proc:close_stdin()
  return collect(run)
end

-- Why `run` failed, with what it wrote until then.
local function failure(run, out, err, exit)
  if not run.killed then
    -- stderr also has status lines, so it counts only for a failure.
    return out .. "\n[the agent failed, exit code " .. exit.exit .. "]\n" .. err:sub(-2000)
  end
  -- A killed den prints no answer, but its session file has what the model wrote.
  local text = run.child and transcript.last_text(log_of(run)) or out
  return text .. "\n[den stopped the agent: " .. run.killed .. "]"
end

-- Runs `run` to its end and keeps its report.
local function execute(run)
  run.state, run.busy, run.started, run.active = "runs", true, den.now(), den.now()
  follow(run)
  local launched, out, err, exit = pcall(launch, run)
  if not launched then out, err, exit = "", tostring(out), { exit = 1 } end
  run.exited = true
  take(run)
  if run.state == "runs" then run.state = exit.exit == 0 and not run.killed and "done" or "failed" end
  local report = out:gsub("%s+$", "")
  if run.state == "failed" then report = failure(run, report, err, exit) end
  if #report > max_report then report = cut.head(report, max_report) .. "\n[the rest is cut]" end
  if run.state == "done" then run.verdict = verdict_in(report) end
  run.report, run.ended, run.busy = report, den.now(), false
  -- After a change of the session, the record would go into the wrong one.
  if runs[run.id] == run then record(run) end
end

---------------------------------------------------------------- the queue

local function deliver(run)
  if run.state == "stopped" or runs[run.id] ~= run then return end
  local head = name_of(run) .. " " .. outcome(run)
  den.prompt(head .. ". This is an automatic message.\n\n" .. run.report, { label = head, session = run.owner })
end

-- Starts what waits, in order, while there is room.
local function start_waiting()
  local room = parallel - #list(is_busy)
  for _, run in ipairs(list(function(run) return run.state == "queued" end)) do
    if room <= 0 then break end
    room = room - 1
    run.state, run.busy = "runs", true
    den.task(function()
      execute(run)
      deliver(run)
      start_waiting()
      show_runs()
    end)
  end
end

-- Takes `run` in. Returns the result of the tool.
local function admit(run, words)
  run.state, run.owner = "queued", session
  runs[run.id] = run
  record(run)
  if not interactive then
    execute(run)
    return { content = run.report, is_error = run.state == "failed" }
  end
  start_waiting()
  show_runs()
  if run.state == "queued" then
    return string.format("[%s %s as run %d; it waits until one of the others ends]", run.agent, words, run.id)
  end
  return string.format("[%s %s as run %d]", run.agent, words, run.id)
end

local function check_room()
  local waiting = #list(function(run) return run.state == "queued" end)
  if waiting >= max_queued then error("delegate: " .. waiting .. " agents wait already; wait for a report", 0) end
end

local function absolute(path)
  if path:match("^[/\\]") or path:match("^%a:[/\\]") then return path end
  return join(den.cwd(), path)
end

local function start(input)
  local agent = by_name[input.agent]
  if not agent then
    local names = {}
    for i, each in ipairs(agents) do names[i] = each.name end
    error("delegate: agent must be one of " .. table.concat(names, ", "), 0)
  end
  local cwd = den.cwd()
  if type(input.cwd) == "string" and input.cwd ~= "" then
    cwd = absolute(input.cwd)
    if not pcall(den.fs.list, cwd) then error("delegate: cwd is no directory: " .. cwd, 0) end
  end
  check_room()
  last_run = last_run + 1
  return admit({ id = last_run, agent = agent.name, task = input.task, cwd = cwd }, "started")
end

local function find(id)
  local run = runs[math.tointeger(tonumber(id))]
  if not run then error("no agent run " .. tostring(id), 0) end
  return run
end

local function resume(input)
  local run = find(input.resume)
  if goes_on(run) then error("delegate: " .. name_of(run) .. " still runs; wait for its report", 0) end
  if not by_name[run.agent] then error("delegate: there is no agent " .. run.agent .. " any more", 0) end
  -- After a stop, the process takes a moment to end.
  while run.busy do
    if den.cancelled() then error("delegate: cancelled", 0) end
    den.sleep(50)
  end
  check_room()
  -- One that ended before its first sign of life has no session, so it starts again with both texts.
  local task = run.child and input.task or run.task .. "\n\n" .. input.task
  return admit({ id = run.id, agent = run.agent, task = task, cwd = run.cwd, child = run.child }, "resumed")
end

local function extend(input)
  local run = find(input.extend)
  local more = agent_files.positive(input.turns)
  if not more then error("delegate: turns must be a whole number above 0", 0) end
  if run.state ~= "runs" or not run.budget then error("delegate: " .. name_of(run) .. " does not run; use resume", 0) end
  if turns_done(run) >= run.budget or run.progress and run.progress.wrapped then
    error("delegate: " .. name_of(run) .. " already writes its report; wait for it, then use resume", 0)
  end
  local most = run.base_budget * 3
  if run.budget >= most then error("delegate: " .. name_of(run) .. " has the most turns it can get, " .. most, 0) end
  local budget = run.budget + math.min(more, most - run.budget)
  den.fs.write(run.budget_file, tostring(budget))
  run.budget = budget
  local notice_at = notice_turn(run.budget)
  run.notice_at = notice_at > turns_done(run) and notice_at or nil
  show_widget()
  return string.format("[%s now has %d turns%s]", name_of(run), run.budget, run.budget == most and ", the most it can get" or "")
end

local function stop(run)
  if not goes_on(run) then return name_of(run) .. " is over already" end
  run.state, run.ended = "stopped", den.now()
  record(run)
  kill(run)
  show_runs()
  return "stopped " .. name_of(run)
end

---------------------------------------------------------------- events

den.on("session_start", function(event)
  if event.session_id ~= session then
    -- Nobody would get the reports of the session before. Its records let the user resume the runs there.
    for _, run in ipairs(list(goes_on)) do
      run.state = "stopped"
      kill(run)
    end
    restore(event.records)
  end
  session, interactive, data_dir = event.session_id, event.interactive, event.data_dir
  remember_model(event)
  show_runs()
end)
den.on("model", remember_model)

-- The model waits for a report that will not come.
den.on("before_turn", function()
  local unheard = {}
  for _, run in ipairs(list(function(run) return run.unheard end)) do
    unheard[#unheard + 1] = name_of(run) .. " (" .. run.unheard .. ")"
    run.unheard = nil
    record(run)
  end
  if #unheard == 0 then return end
  return { message = "These agents ended without a report: " .. table.concat(unheard, ", ")
    .. ". Resume one only if its work is still needed." }
end)

---------------------------------------------------------------- the tool

local names, lines = {}, {}
for i, agent in ipairs(agents) do
  names[i] = agent.name
  lines[i] = "- " .. agent.name .. ": " .. agent.description
end

den.tool({
  name = "delegate",
  description = "Give a self-contained task to a subagent with a context of its own, so that long lookups and separate "
    .. "work stay out of yours. It sees nothing of this conversation: put every fact and path it needs into the task. "
    .. "The call returns at once, and a message brings the report: do other work, or end your turn. "
    .. "For independent tasks, make several calls in one reply; den queues those that have no room. "
    .. "Agents that change files at the same time need separate files.\n"
    .. "A report starts with `done`, `question` or `blocked`. Check a `done` before you rely on it. Settle a `question` "
    .. "yourself or ask the user, and unblock or re-plan a `blocked`; then resume the run, because it keeps its context.\n"
    .. "Give either agent and task, resume and task, extend and turns, or stop.\nAgents:\n" .. table.concat(lines, "\n"),
  parameters = {
    type = "object",
    properties = {
      agent = { type = "string", enum = names },
      task = { type = "string", description = "What to do and what to report back" },
      cwd = { type = "string", description = "The directory where the agent works, such as a git worktree. Default: yours" },
      resume = { type = "integer", description = "Continue the ended run with this number; task is your reply to it" },
      extend = { type = "integer", description = "Raise the turn budget of the run with this number, after a notice" },
      turns = { type = "integer", description = "With extend: how many turns more" },
      stop = { type = "integer", description = "Stop the run with this number" },
    },
  },
  run = function(input)
    if input.stop then return stop(find(input.stop)) end
    if input.extend then return extend(input) end
    if type(input.task) ~= "string" or not input.task:match("%S") then error("delegate: task is required", 0) end
    if input.resume then return resume(input) end
    return start(input)
  end,
})

---------------------------------------------------------------- /agents

local function stop_for_user(run)
  if goes_on(run) then run.unheard = "the user stopped it" end
  return stop(run)
end

local function stop_command(value)
  if value ~= "all" then return stop_for_user(find(value)) end
  local active = list(goes_on)
  -- First those that wait, so that none of them starts.
  for i = #active, 1, -1 do stop_for_user(active[i]) end
  return "stopped " .. #active .. (#active == 1 and " agent" or " agents")
end

local function stop_choices()
  local choices = {}
  for i, run in ipairs(list(goes_on)) do
    choices[i] = { value = run.id, description = run.agent .. ": " .. first_line(run.task) }
  end
  if #choices > 1 then choices[#choices + 1] = { value = "all", description = "All of them" } end
  return choices
end

local function row_of(run)
  local look = looks[run.state]
  local row = { id = run.id, group = "Runs", mark = look.mark, color = look.color,
    label = name_of(run) .. ": " .. first_line(run.task) }
  if run.state == "runs" then
    row.since = run.started
  else
    row.values = { { text = run.state == "queued" and "queued" or outcome(run), color = look.color } }
  end
  return row
end

-- What Enter shows for the row `id`: a run or an agent.
local function page_of(id)
  local agent = by_name[id:match("^agent:(.*)$")]
  if agent then return agent.description .. "\n\nTurn budget: " .. budget_of(agent) end
  local run = find(id)
  if run.state == "queued" then return name_of(run) .. " waits\n\n" .. run.task end
  local text = run.state == "runs" and run.task or run.report
  -- The report of an earlier den is only in the session of the agent.
  if not text and run.child then text = transcript.last_text(log_of(run)) end
  return name_of(run) .. " " .. outcome(run) .. "\n\n" .. (text or "")
end

local function stop_row(id)
  if not tonumber(id) then error("only a run can stop", 0) end
  local run = find(id)
  if not goes_on(run) then error(name_of(run) .. " is over already", 0) end
  stop_for_user(run)
end

local subcommands = {
  { name = "stop", description = "Stop a run, or all", run = stop_command,
    argument = { name = "number", description = "The number of the run, or all", required = true, choices = stop_choices } },
}
for _, agent in ipairs(agents) do
  if agent.path then
    subcommands[#subcommands + 1] = { name = "turns " .. agent.name,
      description = "Set the turn budget of " .. agent.name .. " in its file",
      run = function(value) return agent_files.set_turns(agent, value) end,
      argument = { name = "number", description = "How many turns", required = true } }
  end
end

den.command("agents", function()
  local rows = {}
  for i, run in ipairs(list()) do rows[i] = row_of(run) end
  for _, agent in ipairs(agents) do
    rows[#rows + 1] = { id = "agent:" .. agent.name, group = "Agents", label = agent.name .. ": " .. agent.description }
  end
  return { title = "agents", rows = rows, actions = {
    { key = "enter", label = "show", run = page_of },
    { key = "ctrl+x", label = "stop", run = stop_row },
  } }
end, { description = "The subagents and their runs", subcommands = subcommands })
