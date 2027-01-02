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

--- Returns the agents, sorted by name, and the same by name. An agent is
--- {name, description, path, tools, model, level, instructions}.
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
        instructions = body:match("^%s*(.-)%s*$") })
    end
  end
  add({ name = "worker", description = "Does any self-contained task, with every tool.", instructions = "" })
  table.sort(agents, function(a, b) return a.name < b.name end)
  return agents, by_name
end

return agent_files
