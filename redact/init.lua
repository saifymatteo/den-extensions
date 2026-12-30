-- redact: masks secrets in tool output before the model, the session log and the screen get it.
-- A safety net against accidental exposure, not a secret detector: a command can still encode a
-- secret (base64, hex) past it.
--
-- Three kinds of match:
--   * the secrets of /settings, in auth.json. The mark names the extension and the option.
--   * the value of each variable with a secret name (a part ending in TOKEN, SECRET, KEY,
--     PASSWORD, PASSWD or PASS, or equal to PAT or CREDENTIALS), the data dir's .env included.
--     Values under 8 characters and paths are left alone. The mark names the variable.
--   * known token formats (GitHub, GitLab, Anthropic, OpenAI, Slack, AWS, Google, npm, JWT,
--     private key blocks, bearer tokens). The mark names the format.
--
-- Streamed output goes on line by line: a line is held until its end (\n, or the \r of a progress
-- bar) comes, so a secret split across two reads never shows. The part of a line that never ends
-- shows only in the result.

local hide = require("den.mask").hide

local MIN_VALUE = 8

-- The longest a line is held. Past it, all but the last HOLD_TAIL bytes go on.
local HOLD_MAX, HOLD_TAIL = 16 * 1024, 512

local SUFFIXES = { "TOKEN", "SECRET", "KEY", "PASSWORD", "PASSWD", "PASS" }
local WHOLE = { PAT = true, CREDENTIALS = true, CREDENTIAL = true }

local function secret_name(name)
  for part in name:upper():gmatch("[^_]+") do
    if WHOLE[part] then return true end
    for _, suffix in ipairs(SUFFIXES) do
      if part:sub(-#suffix) == suffix then return true end
    end
  end
  return false
end

local function path_like(value)
  return value:match("^[/~]") or value:match("^%a:[/\\]") or value:match("^%a+:path=") ~= nil
end

-- {value, mark}, longest value first, so a value that holds another one is masked whole.
local values = {}
for name, value in pairs(den.env() or {}) do
  if secret_name(name) and #value >= MIN_VALUE and not path_like(value) then
    values[#values + 1] = { value = value, mark = "[redacted:" .. name .. "]" }
  end
end
for name, value in pairs(den.secrets() or {}) do
  if type(value) == "string" and #value >= MIN_VALUE then
    values[#values + 1] = { value = value, mark = "[redacted:" .. name .. "]" }
  end
end
table.sort(values, function(a, b) return #a.value > #b.value end)

-- {pattern, label, min}: a match of `pattern` with at least `min` bytes is masked. A pattern with a
-- capture keeps the capture (a label such as "Bearer ") and masks the rest.
local FORMATS = {
  { "%-%-%-%-%-BEGIN [%u ]*PRIVATE KEY%-%-%-%-%-.-%-%-%-%-%-END [%u ]*PRIVATE KEY%-%-%-%-%-", "private key", 0 },
  { "%f[%w]sk%-ant%-[%w_%-]+", "Anthropic key", 30 },
  { "%f[%w]sk%-proj%-[%w_%-]+", "OpenAI key", 30 },
  { "%f[%w]sk%-[%w]+", "OpenAI key", 32 },
  { "%f[%w]github_pat_[%w_]+", "GitHub token", 40 },
  { "%f[%w]gh[pousr]_%w+", "GitHub token", 36 },
  { "%f[%w]glpat%-[%w_%-]+", "GitLab token", 26 },
  { "%f[%w]xox[abprs]%-[%w%-]+", "Slack token", 20 },
  { "%f[%w]AKIA[%u%d]+", "AWS key", 20 },
  { "%f[%w]AIza[%w_%-]+", "Google key", 39 },
  { "%f[%w]npm_%w+", "npm token", 40 },
  { "%f[%w]eyJ[%w_%-]+%.eyJ[%w_%-]+%.[%w_%-]+", "JWT", 40 },
  { "([Bb]earer%s+)[%w_%-%.~%+/]+=*", "bearer token", 16 },
}

local function mask(text)
  for _, v in ipairs(values) do text = hide(text, { v.value }, v.mark) end
  for _, f in ipairs(FORMATS) do
    local pattern, mark, min = f[1], "[redacted:" .. f[2] .. "]", f[3]
    -- The position captures give the length of the match; a label capture sits between them.
    text = (text:gsub("()" .. pattern .. "()", function(...)
      local args = { ... }
      local first, last = args[1], args[#args]
      local keep = #args == 3 and args[2] or ""
      if last - first - #keep < min then return nil end
      return keep .. mark
    end))
  end
  return text
end

-- The held part of each running call's output, by call id.
local held = {}

den.on("tool_output", function(event)
  local text = (held[event.id] or "") .. event.text
  local cut = text:match(".*()[\r\n]")
  local open = text:find("%-%-%-%-%-BEGIN [%u ]*PRIVATE KEY") and not text:find("%-%-%-%-%-END [%u ]*PRIVATE KEY")
  if open and #text <= HOLD_MAX then cut = nil end
  if not cut and #text > HOLD_MAX then cut = #text - HOLD_TAIL end
  if not cut then
    held[event.id] = text
    return ""
  end
  held[event.id] = text:sub(cut + 1)
  return mask(text:sub(1, cut))
end)

den.on("tool_result", function(event)
  held[event.id] = nil
  local content = mask(event.content)
  if content == event.content then return nil end
  return { content = content, is_error = event.is_error }
end)
