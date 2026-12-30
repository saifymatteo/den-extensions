-- What needs a fake herdr-core is in test/agent_messages_test.dart of the repository.
local test = require("den.test")

test("den -p has no such tool: the terminal belongs to whoever runs it",
  { env = { HC_TERMINAL_ID = "t1", HC_TERMINAL_SOCKET = "/x.sock" } }, function()
    test.fails(function() test.tool("message_agent", { action = "list" }) end, 'no tool "message_agent"')
  end)
