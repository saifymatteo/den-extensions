-- Whole sessions, with compactions in them, are in test/checkpact_test.dart of the repository.
local test = require("den.test")

local function user(text, extension) return { role = "user", content = { { type = "text", text = text, extension = extension } } } end
local function call(text, name, input)
  return { role = "assistant", content = { { type = "text", text = text }, { type = "tool_call", id = "1", name = name, input = input } } }
end
local function result(text, is_error)
  return { role = "tool", content = { { type = "tool_result", id = "1", content = text, is_error = is_error or false } } }
end
local function reply(text) return { role = "assistant", content = { { type = "text", text = text } } } end
local checkpoint = { goal = "A green build", state = "The parser works", decisions = { "No cache: it was slower" }, next = { "Run the tests" } }

local function compact(messages, manual)
  return test.event("before_compact", { used = 900, limit = 1000, manual = manual or false, messages = messages })
end
local function lacks(text, part) test.equal(text:find(part, 1, true), nil) end

test("asks for a checkpoint at 90 % of the limit, once", function()
  local function ask(used, sent) return #test.event("before_reply", { used = used, limit = 1000, compact_at = 800, sent = sent or {} }) end
  test.equal(ask(719), 0)
  test.equal(ask(720), 1)
  test.equal(ask(790, { "asked" }), 0)
  test.equal(#test.event("before_reply", { used = 50, limit = 0, compact_at = 0, sent = {} }), 0)
end)

test("the setting moves that point", { settings = { ask_at = 50 } }, function()
  test.equal(#test.event("before_reply", { used = 400, limit = 1000, compact_at = 800, sent = {} }), 1)
end)

test("waits for one reply when the model was asked just now", function()
  test.equal(compact({ user("Fix it"), call("Looking", "bash", { command = "ls" }), result("a"), user("ask", "checkpact") }), false)
end)

test("cuts at the checkpoint, inside the turn, and keeps what came after it", function()
  local answer = compact({
    user("Plan?"), reply("1. parse 2. test"), user("Yes, do both"),
    call("Editing", "edit", { path = "parser.lua" }), result("Applied"), user("ask", "checkpact"),
    call("Noting", "checkpoint", checkpoint), result("Saved"),
    call("Testing", "bash", { command = "make test" }), result("ok"),
  })
  test.equal(answer.keep, 9)
  for _, part in ipairs({ "A green build", "The parser works", "No cache: it was slower", "- Run the tests", "- parser.lua",
    "## Your reply before the current prompt\n\n1. parse 2. test", "## The current prompt\n\nYes, do both" }) do
    test.contains(answer.summary, part)
  end
  lacks(answer.summary, "make test")
  lacks(answer.summary, "user: ask")
end)

test("without a checkpoint, keeps the last turn, and the reply before it in full", function()
  local plan = ("A long plan. "):rep(100) .. "The last step."
  local answer = compact({ user("Plan?"), reply(plan), user("ask", "checkpact"), reply("No."), user("Yes"), reply("Done") })
  test.equal(answer.keep, 5)
  lacks(answer.summary, "The current prompt")
  test.contains(answer.summary, "## Your reply before the current prompt\n\nNo.")
  answer = compact({ user("Plan?"), reply(plan), user("Yes"), reply("Done") }, true)
  test.contains(answer.summary, "The last step.")
end)

test("without a checkpoint, cuts a long turn and keeps its last step", function()
  local messages = { user("Fix it"), user("ask", "checkpact") }
  for i = 1, 6 do
    messages[#messages + 1] = call("Step " .. i, "read", { path = "f" .. i })
    messages[#messages + 1] = result(("x"):rep(2000))
  end
  local answer = compact(messages)
  test.equal(answer.keep, #messages - 1)
  test.contains(answer.summary, "## The current prompt\n\nFix it")
end)

test("lists commits, and errors that no later success resolved", function()
  local answer = compact({
    user("Go"),
    call("", "bash", { command = "make" }), result("boom", true),
    call("", "bash", { command = "make" }), result("ok"),
    call("", "bash", { command = "lint" }), result("bad style", true),
    call("", "bash", { command = "git commit -m x" }), result("[main 1a2b3c4] fix: the footer\n 1 file changed"),
    user("More"), reply("Yes"),
  }, true)
  test.contains(answer.summary, "- 1a2b3c4 fix: the footer")
  test.contains(answer.summary, "- bash lint: bad style")
  lacks(answer.summary, "- bash make: boom")
end)

test("after a checkpoint, lists only the steps and errors that came after it", function()
  local answer = compact({
    user("Go"),
    call("Old step", "bash", { command = "make old" }), result("old error", true),
    call("Noting", "checkpoint", checkpoint), result("Saved"),
    call("New step", "bash", { command = "make new" }), result("new error", true),
    user("More"), reply("Yes"),
  }, true)
  for _, part in ipairs({ "A green build", "you: New step", "- bash make new: new error" }) do test.contains(answer.summary, part) end
  for _, part in ipairs({ "Old step", "make old", "old error" }) do lacks(answer.summary, part) end
end)

test("/compact after one turn has nothing to do", function()
  test.equal(compact({ user("Go"), reply("Done") }, true), nil)
end)

test("keeps the summary that the model wrote before", function()
  local answer = compact({ user("Summary of the earlier conversation:\n\nOld facts"), reply("a"), user("b"), reply("c") }, true)
  test.contains(answer.summary, "## Earlier summary\n\nOld facts")
end)

test("takes a text in place of a list", function()
  local input = { goal = "g", state = "s", decisions = "Keep it", next = "Ship it" }
  test.equal(test.tool("checkpoint", input).is_error, false)
  local answer = compact({ user("Go"), call("", "checkpoint", input), result("Saved"), reply("Done") }, true)
  test.contains(answer.summary, "- Ship it")
  test.contains(answer.summary, "- Keep it")
end)

test("a checkpoint while the user is away keeps the reply that the user will answer", function()
  local idle = require("summary").IDLE_ASK
  local messages = {
    user("Plan?"), reply("Shall I do A or B?"), user(idle), call("Noting", "checkpoint", checkpoint), result("Saved"), reply("Checkpoint saved."),
  }
  local function check(answer, keep)
    test.equal(answer.keep, keep)
    test.contains(answer.summary, "## Your reply before the current prompt\n\nShall I do A or B?")
    test.contains(answer.summary, "A green build")
    for _, part in ipairs({ "automatic message", "## The current prompt", "Noting" }) do lacks(answer.summary, part) end
  end
  local first = compact(messages, true)
  check(first, 6)
  -- The user goes on and compacts again: the reply to den is still not the one that counts.
  check(compact({ user("Summary of the earlier conversation:\n\n" .. first.summary), messages[6], user("B"), reply("Done") }, true), 3)
  -- The user goes on without /compact.
  messages[7], messages[8] = user("B"), reply("Done")
  check(compact(messages, true), 7)
end)

test("reads the minutes for each provider and model", function()
  local idle = require("idle")
  local minutes, problem = idle.parse("claude-code=50, openai = 25,router=10, router/gpt=25, router/gpt-old=0")
  test.equal(problem, nil)
  test.equal(minutes("claude-code", nil), 50)
  test.equal(minutes("openai", "gpt-6"), 25)
  test.equal(minutes("openai-eu", "gpt-6"), 0)
  test.equal(minutes("router", "claude"), 10)
  test.equal(minutes("router", "gpt-6"), 25)
  test.equal(minutes("router", "gpt-old-1"), 0)
  test.equal(minutes(nil, nil), 0)
  test.equal(idle.parse("")("openai", "gpt-6"), 0)

  minutes, problem = idle.parse("openai 25, claude-code=50")
  test.contains(problem, '"openai 25"')
  test.equal(minutes("claude-code", nil), 50)
end)

test("a checkpoint needs its fields", function()
  test.equal(test.tool("checkpoint", { goal = "g", state = " ", next = {} }).is_error, true)
  test.equal(test.tool("checkpoint", checkpoint).is_error, false)
end)
