local test = require("den.test")

local function widget()
  local messages = test.messages("widget")
  return messages[#messages].widget
end

test("shows the context from the start and after a reply, in the color of its use", { interactive = true }, function()
  test.equal(widget().count, "0%")
  test.equal(widget().color, "info")

  test.replies({ { text = "Hi.", usage = { input = 119000, output = 1000 } } })
  test.prompt("hello")

  test.equal(test.messages("widget")[1].id, "meter/context")
  test.equal(widget(), {
    title = "Context",
    count = "60%",
    summary = "60% context",
    color = "warning",
    replaces = "meter",
    rows = { { bar = 0.6, color = "warning", values = { { text = "120k of 200k" } } } },
  })
end)

test("a headless run has no widget", function()
  test.replies({ { text = "Hi." } })
  test.prompt("hello")
  test.equal(test.messages("widget"), {})
end)
