-- `agents`: the `delegate` tool runs a subagent as a den process of its own,
-- `den -p`, with its own context (den's docs/adr/0011-subagents.md). In the TUI the call returns at once, and a prompt
-- brings the report; a headless run waits for it.
-- An agent is <name>.md: frontmatter (name, description, tools, model, thinking), then its
-- instructions. The place is ~/.den/agents (den's docs/adr/0023-no-files-of-other-harnesses.md). The files are
-- read once per load; /reload reads them again.
-- $DEN_BIN replaces the den binary.

local paths = require("den.paths")
local parse = require("den.frontmatter").parse
local cut = require("den.text")
local join = paths.join
local max_report = 50 * 1024

local levels = { off = true, minimal = true, low = true, medium = true, high = true, xhigh = true }

---------------------------------------------------------------- agent files

-- The `tools` field, "read, bash" or a list with "- read" lines, as den names: no field, no limit.
local function tool_names(field)
  if not field then return nil end
  local names = {}
  for name in field:gmatch("[%w_][%w_%-]*") do names[#names + 1] = name end
  return table.concat(names, ",")
end

local agents, by_name = {}, {}

local function add(agent)
  if by_name[agent.name] then return end
  agents[#agents + 1], by_name[agent.name] = agent, agent
end

local function load_place(dir)
  local ok, entries = pcall(den.fs.list, dir)
  for _, entry in ipairs(ok and entries or {}) do
    local file_name = entry.type == "file" and entry.name:match("^(.+)%.md$")
    local fields, body
    if file_name then
      local read, text = pcall(den.fs.read, join(dir, entry.name))
      if read then fields, body = parse(text) end
    end
    if fields and fields.description then
      add({ name = fields.name or file_name, description = fields.description, tools = tool_names(fields.tools),
        model = fields.model, level = levels[fields.thinking] and fields.thinking or nil,
        instructions = body:match("^%s*(.-)%s*$") })
    end
  end
end

local den_dir = paths.den()
if den_dir then load_place(join(den_dir, "agents")) end
add({ name = "worker", description = "Does any self-contained task, with every tool.", instructions = "" })
table.sort(agents, function(a, b) return a.name < b.name end)

---------------------------------------------------------------- runs

local session, interactive, data_dir
local current = {} -- provider, model and level of this session
local runs = {} -- each {agent, task, proc, started, state, ended, report}, by number

local function remember_model(event)
  current = { provider = event.provider, model = event.model, level = event.level }
end
local function running()
  local list = {}
  for id, run in ipairs(runs) do
    if run.state == "runs" then list[#list + 1] = run.agent .. " " .. id end
  end
  return list
end

local function seconds(run) return ((run.ended or den.now()) - run.started) // 1000 end

local looks = {
  runs = { mark = "◆", color = "info", words = "runs for" },
  done = { mark = "✓", color = "good", words = "reported after" },
  failed = { mark = "✗", color = "bad", words = "failed after" },
  stopped = { mark = "■", color = "dim", words = "stopped after" },
}

-- Such as "failed after 12 s".
local function outcome(run) return string.format("%s %d s", looks[run.state].words, seconds(run)) end

local function first_line(text) return text:match("^%s*([^\r\n]*)") end

local function row_of(id, run)
  local look = looks[run.state]
  local row = { mark = look.mark, color = look.color, label = run.agent .. " " .. id .. ": " .. first_line(run.task) }
  if run.state == "runs" then
    row.since = run.started
  else
    row.values = { { text = outcome(run), color = look.color } }
  end
  return row
end

local function show_widget()
  local rows = {}
  for id, run in ipairs(runs) do
    if run.state == "runs" then rows[#rows + 1] = row_of(id, run) end
  end
  den.ui.widget("runs", { title = "Subagents", count = #rows, summary = #rows == 1 and "1 agent" or #rows .. " agents",
    replaces = "agents", rows = rows })
end

den.on("session_start", function(event)
  session, interactive, data_dir = event.session_id, event.interactive, event.data_dir
  remember_model(event)
  show_widget()
end)
den.on("model", remember_model)

local function show_running()
  show_widget()
  local list = running()
  den.ui.status("agents", #list > 0 and "◆ " .. table.concat(list, ", ") or nil, { color = "info" })
  den.ui.list_changed("agents")
end

local function argv(agent, task)
  local args = { "--data-dir", data_dir, "--session-dir", join(data_dir, "sessions", "agents"), "--cwd", den.cwd(),
    "--disable", "agents" }
  local function flag(name, value)
    if value then args[#args + 1], args[#args + 2] = name, value end
  end
  local provider, model = (agent.model or ""):match("^([^/]+)/(.+)$")
  flag("--provider", provider or current.provider)
  if provider then flag("--model", model) else flag("--model", agent.model or current.model) end
  flag("--level", agent.level or current.level)
  flag("--tools", agent.tools)
  flag("--parent", session)
  -- The task comes first: /resume names a session by the first line of its prompt.
  local prompt = task:match("^%s*(.*)$")
  if agent.instructions ~= "" then prompt = prompt .. "\n\n# Your instructions\n\n" .. agent.instructions end
  -- The space keeps a task that starts with "/" from running as a command.
  flag("--print", (prompt:sub(1, 1) == "/" and " " or "") .. prompt)
  return args
end

-- Waits for the end of `run` and keeps its report; returns whether it failed.
local function finish(run)
  local out, err, exit = run.proc:collect()
  run.ended = den.now()
  if run.state == "runs" then run.state = exit.exit == 0 and "done" or "failed" end
  local report = out:gsub("%s+$", "")
  if #report > max_report then
    report = cut.head(report, max_report) .. "\n[the rest is cut]"
  end
  -- stderr also has status lines, so it counts only for a failure.
  if run.state == "failed" then
    report = report .. "\n[the agent failed, exit code " .. exit.exit .. "]\n" .. err:sub(-2000)
  end
  run.report = report
  return run.state == "failed"
end

local function stop(id)
  local run = runs[id]
  if not run then error("no agent run " .. tostring(id), 0) end
  if run.state ~= "runs" then return "run " .. id .. " is over already" end
  run.state = "stopped"
  pcall(run.proc.kill, run.proc)
  show_running()
  return "stopped " .. run.agent .. " " .. id
end

local function start(agent, task)
  local limit = den.setting("parallel")
  if #running() >= limit then
    error("delegate: " .. limit .. " agents run already; wait for a report", 0)
  end
  local proc = den.proc.spawn({ cmd = den.env("DEN_BIN") or den.executable(), args = argv(agent, task),
    background = interactive })
  proc:close_stdin()
  local run = { agent = agent.name, task = task, proc = proc, started = den.now(), state = "runs" }
  runs[#runs + 1] = run
  return run, #runs
end

local names, lines = {}, {}
for i, agent in ipairs(agents) do
  names[i] = agent.name
  lines[i] = "- " .. agent.name .. ": " .. agent.description
end

den.tool({
  name = "delegate",
  description = "Give a self-contained task to a subagent with a context of its own, so that long lookups and separate "
    .. "work stay out of yours. It sees nothing of this conversation: put every fact and path it needs into the task. "
    .. "The call returns at once, and a message brings the report. Do other work or end your turn; do not poll. "
    .. "Agents that change files at the same time need separate files.\nAgents:\n" .. table.concat(lines, "\n"),
  parameters = {
    type = "object",
    properties = {
      agent = { type = "string", enum = names },
      task = { type = "string", description = "What to do and what to report back" },
      stop = { type = "integer", description = "Stop the run with this number, in place of a new task" },
    },
  },
  run = function(input)
    if input.stop then return stop(input.stop) end
    local agent = by_name[input.agent]
    if not agent then error("delegate: agent must be one of " .. table.concat(names, ", "), 0) end
    if type(input.task) ~= "string" or not input.task:match("%S") then error("delegate: task is required", 0) end
    local run, id = start(agent, input.task)
    if not interactive then
      local failed = finish(run)
      return { content = run.report, is_error = failed }
    end
    show_running()
    local owner = session
    den.task(function()
      finish(run)
      show_running()
      if run.state == "stopped" or owner ~= session then return end
      local head = run.agent .. " " .. id .. " " .. outcome(run)
      den.prompt(head .. ". This is an automatic message.\n\n" .. run.report, { label = head })
    end)
    return string.format("[%s started as run %d]", agent.name, id)
  end,
})

---------------------------------------------------------------- /agents

local function running_choices()
  local choices = {}
  for id, run in ipairs(runs) do
    if run.state == "runs" then
      choices[#choices + 1] = { value = id, description = run.agent .. ": " .. first_line(run.task) }
    end
  end
  return choices
end

-- What Enter shows for the row `id`: a run or an agent.
local function page_of(id)
  local agent = by_name[id:match("^agent:(.*)$")]
  if agent then return agent.description end
  local run = runs[math.tointeger(tonumber(id))]
  local text = run.state == "runs" and run.task or run.report
  return run.agent .. " " .. id .. " " .. outcome(run) .. "\n\n" .. (text or "")
end

local function stop_row(id)
  local number = math.tointeger(tonumber(id))
  local run = runs[number]
  if not run then error("only a run can stop", 0) end
  if run.state ~= "runs" then error(run.agent .. " " .. id .. " is over already", 0) end
  stop(number)
end

den.command("agents", function()
  local rows = {}
  for id, run in ipairs(runs) do
    local row = row_of(id, run)
    row.id, row.group = id, "Runs"
    rows[#rows + 1] = row
  end
  for _, agent in ipairs(agents) do
    rows[#rows + 1] = { id = "agent:" .. agent.name, group = "Agents", label = agent.name .. ": " .. agent.description }
  end
  return { title = "agents", rows = rows, actions = {
    { key = "enter", label = "show", run = page_of },
    { key = "ctrl+x", label = "stop", run = stop_row },
  } }
end, {
  description = "The subagents and their runs",
  subcommands = {
    { name = "stop", description = "Stop a run", run = function(id) return stop(math.tointeger(tonumber(id))) end,
      argument = { name = "number", description = "The number of the run", required = true, choices = running_choices } },
  },
})
