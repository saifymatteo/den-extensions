-- `herdr`: two programs have the name herdr, and den works in both. Each part does
-- nothing outside its own program. report_pane is for herdr, record_tab for the Herdr GUI.

-- report_pane: reports den to herdr (https://herdr.dev), the terminal workspace manager for coding agents,
-- as herdr's "add herdr support to your agent" guide describes. herdr then shows den's state in its
-- sidebar, notifies when a turn ends, and reopens the session in the same pane after a restart.
--
-- Only inside a herdr pane (HERDR_ENV=1 with HERDR_PANE_ID and HERDR_BIN_PATH set), and only in
-- the TUI: `den -p` in a pane belongs to whatever runs it. Outside, it does nothing.
--
--   session_start  idle, with the session id and the resume command `den [--data-dir <dir>] -r <id>`
--   before_turn    working
--   stop           idle (after a failed turn too)
--   shutdown       release the pane, waited for
--
-- Reports run in the background and their failures are ignored: herdr never slows den down.
local function report_pane()
  local TIMEOUT = 5000

  local pane = den.env("HERDR_PANE_ID")
  local bin = den.env("HERDR_BIN_PATH")
  local inside = den.env("HERDR_ENV") == "1" and pane and pane ~= "" and bin and bin ~= ""
  if not inside then return end

  local active = false

  -- Each report needs a higher seq than the last, across restarts too: a millisecond timestamp,
  -- bumped when two reports fall in the same millisecond.
  local last_seq = 0
  local function seq()
    last_seq = math.max(last_seq + 1, den.now())
    return tostring(last_seq)
  end

  -- Runs herdr with `args`; returns the process, or nil when it cannot start.
  local function run(args)
    local ok, proc = pcall(den.proc.spawn, { cmd = bin, args = args, timeout = TIMEOUT })
    return ok and proc or nil
  end

  -- The command that reopens session `id`: `den -r <id>`, with `--data-dir` when den keeps its
  -- sessions somewhere other than ~/.den.
  local function resume_argv(id, data_dir)
    local argv = { "den" }
    if data_dir and data_dir ~= require("den.paths").den() then
      argv[#argv + 1], argv[#argv + 2] = "--data-dir", data_dir
    end
    argv[#argv + 1], argv[#argv + 2] = "-r", id
    return argv
  end

  local function report(state, session)
    local args = { "pane", "report-agent", pane, "--source", "den", "--agent", "den", "--state", state, "--seq", seq() }
    if session then
      for _, a in ipairs({ "--agent-session-id", session.session_id, "--" }) do args[#args + 1] = a end
      for _, a in ipairs(resume_argv(session.session_id, session.data_dir)) do args[#args + 1] = a end
    end
    run(args)
  end

  den.on("session_start", function(event)
    active = event.interactive == true
    if active then report("idle", event) end
  end)

  den.on("before_turn", function()
    if active then report("working") end
  end)

  den.on("stop", function()
    if active then report("idle") end
  end)

  den.on("shutdown", function()
    if not active then return end
    local proc = run({ "pane", "release-agent", pane, "--source", "den", "--agent", "den", "--seq", seq() })
    if proc then pcall(proc.wait, proc) end
  end)
end

-- record_tab: keeps the session of den on its Herdr GUI terminal, in the label `settings.pi-resume`.
-- A shell profile can read the label after a reboot or a crash, and reopen the session. Pi and
-- Claude Code use the same label; its name predates den.
--
-- den also sends the terminal a resume command (OSC 7577), but a shell profile that replaces the
-- shell, as Lig does, loses it.
--
--   session_start, before_turn  write the record when it changed
--   shutdown                    remove it after a quit; a signal or /reload keeps it
--
-- Only in the TUI, in a kept terminal that sits in a tab of the GUI. Failures are ignored.
local function record_tab()
  local LABEL = "settings.pi-resume"
  local TIMEOUT = 3000

  local terminal, socket, scope = den.env("HC_TERMINAL_ID"), den.env("HC_TERMINAL_SOCKET"), den.env("HC_SCOPE")
  if not (terminal and socket and scope) or den.platform() == "windows" then return end
  -- Inside tmux, or started by pi's shell tool, the terminal belongs to another program.
  if den.env("TMUX") or den.env("PI_SESSION_ID") then return end

  local bin = den.env("DEN_HERDR_CORE_BIN") or "herdr-core"
  local record -- what this session should have in the label
  local written -- what den last wrote

  -- Runs herdr-core with `args`; returns its JSON answer, or nil on any failure.
  local function core(args)
    args[#args + 1] = "--json"
    local ok, answer = pcall(function()
      local proc = den.proc.spawn({ cmd = bin, args = args, env = { HC_SOCKET = socket }, timeout = TIMEOUT })
      local out, _, exit = proc:collect()
      return exit.exit == 0 and den.json.decode(out) or nil
    end)
    return ok and answer or nil
  end

  local function labels()
    local t = core({ "get", terminal })
    return t and t.keep and t.labels or {}
  end

  local function remember()
    if not record or record == written then return end
    local current = labels()
    if not (current["herdr.space"] and current["herdr.tab"]) then return end
    if core({ "label", terminal, LABEL .. "=" .. record }) then written = record end
  end

  den.on("session_start", function(event)
    if not event.interactive then return end
    record = den.json.encode({
      version = 1,
      agent = "den",
      scope = scope,
      session = event.session_id,
      file = event.data_dir .. "/sessions/" .. event.session_id .. ".jsonl",
      cwd = den.cwd(),
      -- Set by a shell profile that started den: it then knows the record as its own.
      owner = den.env("SETTINGS_PI_RESUME_OWNER") or "den",
    })
    remember()
  end)

  den.on("before_turn", function() remember() end)

  den.on("shutdown", function(event)
    if event.reason ~= "quit" or not written then return end
    if labels()[LABEL] == written then core({ "label", terminal, LABEL .. "=" }) end
  end)
end

report_pane()
record_tab()
