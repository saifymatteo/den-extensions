-- What needs a server is in test/web_test.dart of the repository.
local test = require("den.test")

local function status()
  local messages = test.messages("status")
  return #messages > 0 and messages[#messages].text or nil
end

local function has_no_search()
  test.fails(function() test.tool("search", { query = "den" }) end, 'no tool "search"')
end

-- Variables of 9router, which an old version read.
local env = { ROUTER_API_BASE = "http://127.0.0.1:1/v1", ROUTER_API_KEY = "k" }

test("exa without a key says what is missing", { settings = { service = "exa" }, env = env }, function()
  test.contains(status(), "set the API key in /settings")
  has_no_search()
end)

test("custom without a URL says what is missing", { settings = { service = "custom" }, env = env }, function()
  test.contains(status(), "set the server URL in /settings")
  has_no_search()
end)

test("off says nothing; there is fetch but no search", { env = env }, function()
  test.equal(status(), nil)
  has_no_search()
  local result = test.tool("fetch", { url = "no-url" })
  test.equal(result.content, "fetch: url must be an http(s) URL")
end)
