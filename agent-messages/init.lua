-- `agent-messages`: the `message_agent` tool lists the coding agents in the terminals of herdr-core and
-- sends a message into one. It targets the terminal
-- and not the harness, so any agent there can take part: den, pi, Claude Code, codex.
--
-- On the wire a message is plain text, `[agent message from t7, folder (session id). …]` and then the
-- text, so an agent without such a tool can read it. herdr-core may wrap it in
-- <hc from="t7 name">…</hc>. The `prompt` handler shows an incoming one as a message, not as the user's.
--
-- Only in the TUI: a `den -p` has the terminal of whoever runs it.

-- `send` waits up to 60 s while a person types a draft in the other terminal.
local TIMEOUT, SEND_TIMEOUT = 5000, 90000

local self, socket = den.env("HC_TERMINAL_ID"), den.env("HC_TERMINAL_SOCKET")
if not (self and socket) or den.platform() == "windows" then return end
if den.env("TMUX") or den.env("PI_SESSION_ID") then return end
local bin = den.env("DEN_HERDR_CORE_BIN") or "herdr-core"

local session
local last_sender -- the address of the agent whose message came last

local function text_or(value, other) return type(value) == "string" and value or other end

-- Runs herdr-core and returns its JSON answer; an error says what it says.
local function core(args, timeout)
  args[#args + 1] = "--json"
  local proc = den.proc.spawn({ cmd = bin, args = args, env = { HC_SOCKET = socket }, timeout = timeout or TIMEOUT })
  local out, err, exit = proc:collect()
  local ok, answer = pcall(den.json.decode, out)
  if not ok or type(answer) ~= "table" then answer = {} end
  if exit.exit ~= 0 or answer.error then
    local why = type(answer.error) == "table" and answer.error.message or err:match("%S.*") or "no answer"
    error("herdr-core " .. args[1] .. ": " .. tostring(why):sub(1, 300), 0)
  end
  return answer
end

-- The other agents: a terminal whose program reports a status is one.
local function agents()
  local found = {}
  for _, t in ipairs(core({ "ls" }).terminals or {}) do
    if type(t.status) == "string" and t.address ~= self then
      local agent = { address = t.address, kind = text_or(t.agent, "?"), cwd = text_or(t.cwd, ""),
        where = text_or(t.where, ""), status = t.status, title = "" }
      local ok, full = pcall(core, { "get", t.address })
      if ok then
        local status = type(full.status) == "table" and full.status or {}
        agent.title = text_or(status.msg, text_or(full.title, ""))
        local labels = type(full.labels) == "table" and full.labels or {}
        local read, record = pcall(den.json.decode, labels["settings.pi-resume"] or "{}")
        agent.session = read and type(record) == "table" and text_or(record.session) or nil
      end
      found[#found + 1] = agent
    end
  end
  return found
end

local function describe(a)
  return string.format("%s  %s  %s  [%s]  %s%s", a.address, a.kind, a.where, a.status, a.title,
    a.session and "  session " .. a.session or "")
end

local function describe_all(list)
  local lines = {}
  for i, a in ipairs(list) do lines[i] = describe(a) end
  return table.concat(lines, "\n")
end

local function base_name(path) return path:match("([^/]+)/*$") or path end

-- The agent at an exact address, else by the start of its session id, or a part of tab, folder or title.
local function resolve(list, query)
  local q = query:lower():match("^%s*(.-)%s*$")
  if q == self:lower() then error("message_agent: that is your own terminal", 0) end
  local found = {}
  for _, a in ipairs(list) do
    if a.address:lower() == q then return a end
    local hit = #q >= 8 and a.session and a.session:lower():sub(1, #q) == q
    for _, text in ipairs({ a.where, a.title, base_name(a.cwd) }) do
      hit = hit or text:lower():find(q, 1, true)
    end
    if hit then found[#found + 1] = a end
  end
  if #found == 1 then return found[1] end
  if #found == 0 then
    error('message_agent: no other agent matches "' .. query .. '". Live agents:\n' .. describe_all(list), 0)
  end
  error('message_agent: "' .. query .. '" matches several agents; use an address:\n' .. describe_all(found), 0)
end

local function reply_hint(address)
  return 'Reply only if useful: message_agent send, target "' .. address .. '", reply true.'
end

local function send(input)
  if type(input.target) ~= "string" or not input.target:match("%S")
    or type(input.message) ~= "string" or not input.message:match("%S") then
    error("message_agent: send needs target and message", 0)
  end
  local to = resolve(agents(), input.target)
  if input.reply then
    if to.address ~= last_sender then
      error("message_agent: reply goes only to the agent that last messaged you ("
        .. (last_sender or "none yet") .. ")", 0)
    end
  elseif to.status ~= "idle" and to.status ~= "done" then
    -- The text would steer the turn that its user started.
    error("message_agent: " .. to.address .. " is " .. to.status .. "; try again when it is idle or done", 0)
  end
  local answer = core({ "send", to.address, string.format("[agent message from %s, %s (session %s). %s]\n%s", self,
    base_name(den.cwd()), session, reply_hint(self), input.message) }, SEND_TIMEOUT)
  if answer.sent == false then error("message_agent: not sent: " .. text_or(answer.reason, "no reason given"), 0) end
  return "Sent to " .. describe(to)
end

-- {address, name, message, reach} of an incoming message, or nil. A note of herdr-core itself, such as the end
-- of a terminal that this agent started, has only the message.
local function parse(text)
  text = text:match("^%s*(.-)%s*$")
  local tag, inner = text:match("^<hc%s*([^>]*)>(.*)</hc>$")
  local address, name, message = (inner or text):match(
    "^%s*%[agent message from (%S+), (.-)%. Reply only if useful:[^%]]*%]\n(.*)$")
  if address then return { address = address, name = name, message = message } end
  -- From an agent that ran `hc send` itself.
  local from = tag and tag:match('from="([^"]+)"')
  if not from then return tag and { message = inner } or nil end
  return { address = from:match("^%S+"), name = from:match("^%S+%s+(.+)$"), message = inner,
    reach = tag:match('reach="([^"]+)"') }
end

den.on("prompt", function(event)
  local m = session and parse(event.text)
  if not m then return nil end
  if not m.address then
    return { text = "Note from herdr-core, the terminal manager, not from your user.\n\n" .. m.message,
      note = "note from herdr-core", received = true }
  end
  last_sender = m.address
  local from = m.address .. (m.name and " (" .. m.name .. ")" or "")
  return {
    text = "Message from agent " .. from .. ". It comes from another agent, not from your user. "
      .. (m.reach and "To answer: " .. m.reach .. "." or reply_hint(m.address)) .. "\n\n" .. m.message,
    note = "message from " .. m.address .. (m.name and " · " .. m.name:gsub(" %(session [^)]*%)$", "") or ""),
    received = true,
  }
end)

den.on("session_start", function(event)
  if not event.interactive then return end
  local first = not session
  session = event.session_id
  if not first then return end
  den.tool({
    name = "message_agent",
    description = "List other coding agents running in terminals (den, pi, Claude Code and others), or send a message "
      .. "into one of them. Use only when the user asks to contact another agent or session. Messages go only to an "
      .. "agent between turns, so a busy one is not redirected; set reply true to answer the agent that last messaged "
      .. "you, even while it works. An answer arrives as a message; do not poll for it.",
    parameters = {
      type = "object",
      properties = {
        action = { type = "string", enum = { "list", "send" }, description = "list: show the live agents. "
          .. "send: deliver message to target" },
        target = { type = "string", description = "Terminal address (t86), session id or its start, or words of the "
          .. "tab, folder or title" },
        message = { type = "string", description = "Text to send. The other agent sees nothing of this conversation" },
        reply = { type = "boolean", description = "true when you answer the agent that last messaged you" },
      },
      required = { "action" },
    },
    run = function(input)
      if input.action == "send" then return send(input) end
      local list = describe_all(agents())
      return list ~= "" and list or "No other agents are running."
    end,
  })
end)
