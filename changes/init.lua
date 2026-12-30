-- `changes`: the widget Changed files shows the uncommitted changes of the git
-- repository around the working directory. It asks git at the session start, after each tool call and
-- after each turn, outside the turn, so no tool call waits for it. A headless run has no widgets.

local max_files = 8
local green, red, orange, blue = "good", "bad", "warning", "info"
local marks = { A = green, D = red, M = orange, R = blue, U = red }

-- Runs git and returns its output, or nil when it failed.
local function git(...)
  -- No optional locks: a commit of somebody else must not fail because of this look.
  -- No fsmonitor: it would start a program that the configuration of the repository names.
  local proc = den.proc.spawn({ cmd = "git", background = true, timeout = 10000,
    args = { "--no-optional-locks", "-c", "core.fsmonitor=false", ... } })
  proc:close_stdin()
  local out, _, exit = proc:collect()
  return exit.exit == 0 and out or nil
end

-- The parts of `text`, each of which ends with a zero byte.
local function fields(text) return text:gmatch("([^%z]*)%z") end

-- One letter for the two of `git status`: index and working tree.
local function mark_of(state)
  if state == "??" then return "A" end
  if state:find("U") or state == "AA" or state == "DD" then return "U" end
  for _, letter in ipairs({ "R", "A", "D" }) do
    if state:find(letter) then return letter end
  end
  return "M"
end

-- Each changed file as {path, mark}, and the lines {added, removed} by path.
local function read_changes()
  local status = git("status", "--porcelain", "-z")
  if not status then return nil end
  local files, lines = {}, {}
  local next_field = fields(status)
  for entry in next_field do
    local state, path = entry:sub(1, 2), entry:sub(4)
    files[#files + 1] = { path = path, mark = mark_of(state) }
    -- The old name of a renamed or copied file follows.
    if state:find("[RC]") then next_field() end
  end
  -- Fails before the first commit; the files show without their lines then.
  next_field = fields(#files > 0 and git("diff", "HEAD", "--numstat", "-z", "--no-ext-diff", "--no-textconv") or "")
  for entry in next_field do
    local added, removed, path = entry:match("^(%S+)\t(%S+)\t(.*)$")
    -- A renamed file has its old and its new name in fields of their own.
    if path == "" then
      next_field()
      path = next_field()
    end
    -- A binary file has "-" for both.
    if path then lines[path] = { added = tonumber(added), removed = tonumber(removed) } end
  end
  return files, lines
end

local function counts(added, removed)
  local values = {}
  if added > 0 then values[#values + 1] = { text = "+" .. added, color = green } end
  if removed > 0 then values[#values + 1] = { text = "-" .. removed, color = red } end
  return values
end

local function show(files, lines)
  local rows, added, removed = {}, 0, 0
  for i, file in ipairs(files) do
    local changed = lines[file.path] or {}
    added, removed = added + (changed.added or 0), removed + (changed.removed or 0)
    if i <= max_files then
      rows[i] = { mark = file.mark, color = marks[file.mark], label = file.path, cut = "start",
        values = counts(changed.added or 0, changed.removed or 0) }
    end
  end
  if #files > max_files then rows[#rows + 1] = { mark = "…", label = (#files - max_files) .. " more" } end
  local summary = { #files == 1 and "1 file" or #files .. " files" }
  for _, value in ipairs(counts(added, removed)) do summary[#summary + 1] = value.text end
  den.ui.widget("files", { title = "Changed files", count = #files, summary = table.concat(summary, " "), rows = rows })
end

-- `active`: the session has a screen and there is a git.
local active, running, again = false, false, false

-- One look at a time; a change during it starts one more.
local function refresh()
  again = true
  if running then return end
  running = true
  den.task(function()
    while again do
      again = false
      local ok, files, lines = pcall(read_changes)
      -- No repository, or git took too long.
      if ok then show(files or {}, lines or {}) end
    end
    running = false
  end)
end

den.on("session_start", function(event)
  if not event.interactive or not den.proc.which("git") then return end
  active = true
  show({}, {})
  refresh()
end)
den.on("tool_result", function() if active then refresh() end end)
den.on("stop", function() if active then refresh() end end)
