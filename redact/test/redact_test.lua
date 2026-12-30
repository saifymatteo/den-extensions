local test = require("den.test")

local token = "tok-9f8e7d6c5b4a3210"

-- A tool that streams each of `chunks` as output, then returns them joined.
den.tool({
  name = "emit",
  description = "streams chunks",
  parameters = { type = "object" },
  run = function(input, call)
    for _, chunk in ipairs(input.chunks) do call.output(chunk) end
    return table.concat(input.chunks)
  end,
})

-- Runs one turn in which `emit` gives `chunks`. Returns the result and the list of streamed texts.
local function emit(chunks)
  test.replies({
    { tool_calls = { { id = "e1", name = "emit", input = { chunks = chunks } } } },
    { text = "Done." },
  })
  test.prompt("go")
  local streamed = {}
  for i, message in ipairs(test.messages("tool_output")) do streamed[i] = message.text end
  return test.messages("tool_result")[1].content, streamed
end

test("a value of a secret-named variable is masked in the result, the stream and the log",
  { env = { MY_API_TOKEN = token } }, function()
    test.command("new") -- den then sends the path of the log
    local result, streamed = emit({ "key: " .. token .. "\n" })
    test.equal(result, "key: [redacted:MY_API_TOKEN]\n")
    test.equal(table.concat(streamed), "key: [redacted:MY_API_TOKEN]\n")

    -- The input of the tool holds the secret: only results and output are masked.
    local logged
    for line in test.read(test.messages("session")[1].log):gmatch("[^\n]+") do
      if den.json.decode(line).type == "tool_result" then logged = line end
    end
    test.contains(logged, "[redacted:MY_API_TOKEN]")
    assert(not logged:find(token, 1, true))
  end)

test("a secret from the .env file of the data dir is masked too",
  { files = { ["~/.den/.env"] = "CLAUDE_CODE_OAUTH_TOKEN=" .. token .. "\n" } }, function()
    test.equal(emit({ "env: " .. token }), "env: [redacted:CLAUDE_CODE_OAUTH_TOKEN]")
  end)

test("a secret of another extension is masked, with the name of its option",
  { files = { ["~/.den/auth.json"] = '{"web": {"key": "plain-value-123"}}' } }, function()
    test.equal(emit({ "key: plain-value-123" }), "key: [redacted:web.key]")
  end)

test("known token formats are masked without a variable", function()
  -- Put together here, so that no scanner takes them for real ones.
  local github = "ghp_" .. ("a1"):rep(18)
  local anthropic = "sk-ant-" .. "api03-" .. ("b2"):rep(20)
  local bearer = ("c3"):rep(12)
  test.equal(emit({ "gh " .. github .. "\nclaude " .. anthropic .. "\nAuthorization: Bearer " .. bearer .. "\n" }),
    "gh [redacted:GitHub token]\nclaude [redacted:Anthropic key]\nAuthorization: Bearer [redacted:bearer token]\n")
end)

test("paths, short values and other variables stay as they are",
  { env = { SSH_AUTH_SOCK = "/run/user/1000/keyring/ssh", DB_PASS = "abc123", USER_NAME = "somebody" } }, function()
    local text = "sock /run/user/1000/keyring/ssh pass abc123 user somebody sk-short\n"
    test.equal(emit({ text }), text)
  end)

test("a secret split across two chunks never streams; complete lines stream before the result",
  { env = { MY_API_TOKEN = token } }, function()
    local result, streamed = emit({ "first line\nkey: " .. token:sub(1, 6), token:sub(7) .. " end\n" })
    test.equal(streamed[1], "first line\n")
    test.equal(table.concat(streamed), "first line\nkey: [redacted:MY_API_TOKEN] end\n")
    local shown = table.concat(streamed) .. result
    assert(not shown:find(token:sub(1, 6), 1, true))
  end)

test("a private key block is held while it streams and masked whole", function()
  local key = "PRIVATE KEY-----"
  local result, streamed = emit({ "before\n-----BEGIN " .. key .. "\nabc\n", "def\n-----END " .. key .. "\nafter\n" })
  test.equal(table.concat(streamed), "before\n[redacted:private key]\nafter\n")
  test.equal(result, "before\n[redacted:private key]\nafter\n")
end)

test("a progress bar streams: a carriage return ends a line too", function()
  local _, streamed = emit({ "10%\r", "20%\r" })
  test.equal(streamed, { "10%\r", "20%\r" })
end)

test("a partial last line that never ends shows only in the result", { env = { MY_API_TOKEN = token } }, function()
  local result, streamed = emit({ "done\npartial " .. token })
  test.equal(table.concat(streamed), "done\n")
  test.equal(result, "done\npartial [redacted:MY_API_TOKEN]")
end)
