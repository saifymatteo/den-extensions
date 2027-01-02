-- The agent files: <name>.md with frontmatter, in ~/.den/agents.
local paths = require("den.paths")
local parse = require("den.frontmatter").parse

local agent_files = {}

local levels = { off = true, minimal = true, low = true, medium = true, high = true, xhigh = true }

--- The names in a list such as "read, bash", or in one with "- read" lines.
function agent_files.names_in(field)
  local names = {}
  for name in field:gmatch("[%w_][%w_%-]*") do names[#names + 1] = name end
  return names
end

--- `value` as a whole number above 0, or nil.
function agent_files.positive(value)
  local number = math.tointeger(tonumber(value))
  return number and number > 0 and number or nil
end

--- Returns the agents, sorted by name, and the same by name. An agent is
--- {name, description, path, tools, model, level, max_turns, instructions}.
function agent_files.load()
  local agents, by_name = {}, {}
  local function add(agent)
    if by_name[agent.name] then return end
    agents[#agents + 1], by_name[agent.name] = agent, agent
  end

  local dir = paths.den() and paths.join(paths.den(), "agents")
  local found, entries = pcall(den.fs.list, dir)
  for _, entry in ipairs(found and entries or {}) do
    local file_name = entry.type == "file" and entry.name:match("^(.+)%.md$")
    local path = paths.join(dir, entry.name)
    local fields, body
    if file_name then
      local read, text = pcall(den.fs.read, path)
      if read then fields, body = parse(text) end
    end
    if fields and fields.description then
      add({ name = fields.name or file_name, description = fields.description, path = path,
        -- The names of den. No field, no limit.
        tools = fields.tools and table.concat(agent_files.names_in(fields.tools), ","),
        model = fields.model, level = levels[fields.thinking] and fields.thinking or nil,
        max_turns = agent_files.positive(fields.maxTurns), instructions = body:match("^%s*(.-)%s*$") })
    end
  end
  add({ name = "worker", description = "Does any self-contained task, with every tool.", instructions = "" })
  table.sort(agents, function(a, b) return a.name < b.name end)
  return agents, by_name
end

--- Writes `maxTurns` into the frontmatter of the agent file and leaves the rest as it is.
function agent_files.set_turns(agent, value)
  local turns = agent_files.positive(value)
  if not turns then error("give a whole number above 0", 0) end
  local text = den.fs.read(agent.path)
  local carriage = text:match("^%-%-%-(\r?)\n")
  local head_end = carriage and text:find("\n---", 4, true)
  if not head_end then error(agent.path .. " has no frontmatter any more", 0) end
  local head, rest = text:sub(1, head_end), text:sub(head_end + 1)
  local field = "maxTurns: " .. turns .. carriage
  local from, to = head:find("\nmaxTurns:[^\n]*")
  if from then
    -- An indented line goes on with the old value.
    local _, more = head:find("^\n[ \t]+%S[^\n]*", to + 1)
    while more do
      to = more
      _, more = head:find("^\n[ \t]+%S[^\n]*", to + 1)
    end
    head = head:sub(1, from) .. field .. head:sub(to + 1)
  else
    head = head .. field .. "\n"
  end
  den.fs.write(agent.path, head .. rest)
  agent.max_turns = turns
  return string.format("%s gets %d turns from its next run on, as %s now says", agent.name, turns, agent.path)
end

return agent_files
