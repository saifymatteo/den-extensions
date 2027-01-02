-- What needs a server is in test/hindsight_test.dart of the repository.
local test = require("den.test")

-- Nothing listens on port 1.
local down = { ["~/.hindsight/coding-agent.json"] = '{"serverMode": "self-hosted", "apiUrl": "http://127.0.0.1:1"}' }

local function status()
  local messages = test.messages("status")
  return #messages > 0 and messages[#messages].text or ""
end

test("without a config the extension stays silent", function()
  test.replies({ { text = "Hi." } })
  test.equal(test.prompt("hello"), "Hi.")
  test.equal(test.messages("status"), {})
  test.equal(test.messages("error"), {})
end)

test("with the server down the turn continues and a status item shows the failure", { files = down }, function()
  test.replies({ { text = "Still here." } })
  test.equal(test.prompt("hello"), "Still here.")
  test.equal(test.messages("error"), {})
  test.contains(status(), "failed")
end)

test("the TUI says at the start that the server does not answer", { files = down, interactive = true }, function()
  test.wait(function() return status():find("server check failed", 1, true) end)
end)

test("without a config, /hindsight and its subcommands say so", function()
  for _, args in ipairs({ "", "refresh", "refresh all" }) do
    test.contains(test.command("hindsight", args), "Hindsight has no config")
  end
end)
