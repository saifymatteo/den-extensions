-- `web`: the `fetch` and `search` tools. /settings chooses the service:
--   off     `fetch` reads pages directly, and there is no `search` (the default)
--   exa     https://exa.ai
--   custom  a server of your own at the URL from /settings: POST <url>/search
--           {query, search_type, max_results, model} and POST <url>/web/fetch {url, format, max_characters, model}
-- The key comes from /settings, else from $WEB_API_KEY. When the service fails, `fetch` reads the page directly.

local json = den.json
local cut = require("den.text")
local mask = require("den.mask")
local TIMEOUT = 30000
-- The most a page may send, and the most a result holds.
local MAX_BODY, MAX_RESULT = 5 * 1024 * 1024, 50 * 1024

local function text_or_nil(value) return type(value) == "string" and value ~= "" and value or nil end

local service, key = den.setting("service"), text_or_nil(den.setting("key")) or text_or_nil(den.env("WEB_API_KEY"))
local base = service == "exa" and "https://api.exa.ai" or den.setting("url"):gsub("/+$", "")
-- Only for the tests, which must not reach the real service.
if service == "exa" then base = den.env("WEB_EXA_URL") or base end

-- What the user must still set, or nil.
local missing
if service == "exa" and not key then missing = "set the API key in /settings" end
if service == "custom" and not base:match("^https?://") then missing = "set the server URL in /settings" end
local ready = service ~= "off" and not missing
if missing then
  den.on("session_start", function() den.ui.status("web", "web: " .. missing, { color = "warning" }) end)
end

-- Sends a request and reads the whole body. Uses den.http.open, which a cancel closes.
local function send(request)
  request.timeout = TIMEOUT
  local response = den.http.open(request)
  local parts, size = {}, 0
  local ok, err = pcall(function()
    while size < MAX_BODY do
      local chunk = response:read()
      if not chunk then break end
      parts[#parts + 1], size = chunk, size + #chunk
    end
  end)
  response:close()
  if not ok then error(err, 0) end
  return response, table.concat(parts)
end

-- Both services take the key as a bearer token.
local function ask(path, body)
  local headers = { ["content-type"] = "application/json" }
  if key then headers.authorization = "Bearer " .. key end
  local response, text = send({ method = "POST", url = base .. path, headers = headers, body = json.encode(body) })
  if response.status ~= 200 then
    -- A server may echo the key in an error.
    error("status " .. response.status .. ": " .. mask.hide(text, { key }):sub(1, 300), 0)
  end
  local ok, value = pcall(json.decode, text)
  if not ok or type(value) ~= "table" then error("the answer is not JSON", 0) end
  return value
end

-- At most `limit` bytes of `text`, with a note when it is longer.
local function clip(text, limit)
  if #text <= limit then return text end
  return cut.head(text, limit) .. "\n\n[cut: " .. #text .. " bytes in all]"
end

local ENTITIES = { amp = "&", lt = "<", gt = ">", quot = '"', apos = "'", nbsp = " " }

-- The text of an HTML page, one block per line. Not markdown, but readable without the server.
local function page_text(html)
  for _, tag in ipairs({ "script", "style", "head", "svg" }) do
    local any_case = tag:gsub("%a", function(c) return "[" .. c .. c:upper() .. "]" end)
    html = html:gsub("<" .. any_case .. "[%s>].-</" .. any_case .. "%s*>", " ")
  end
  html = html:gsub("<!%-%-.-%-%->", " "):gsub("%s+", " ")
  html = html:gsub("<(/?)(%w+)[^>]*>", function(close, tag)
    tag = tag:lower()
    if tag == "br" or tag == "p" or tag == "div" or tag == "tr" or tag == "pre" or tag:match("^h%d$") then return "\n" end
    if tag == "li" and close == "" then return "\n- " end
    return ""
  end)
  html = html:gsub("<[^>]*>", "")
  html = html:gsub("&#(%d+);", function(n)
    local ok, char = pcall(utf8.char, tonumber(n))
    return ok and char or nil
  end):gsub("&(%w+);", ENTITIES)
  return (html:gsub("[ \t]*\n[ \t]*", "\n"):gsub("\n\n+", "\n\n"):gsub("^%s+", ""):gsub("%s+$", ""))
end

local function fetch_direct(url, format)
  local response, body = send({ url = url, headers = { accept = "text/html, text/*, application/json" } })
  if response.status >= 400 then error("status " .. response.status, 0) end
  local html = (response.headers["content-type"] or ""):find("html", 1, true)
  return html and format ~= "html" and page_text(body) or body
end

local function fetch_service(url, format, limit)
  local page, text
  if service == "exa" then
    page = (ask("/contents", { urls = { url }, text = { maxCharacters = limit } }).results or {})[1] or {}
    text = page.text
  else
    page = ask("/web/fetch", { model = "exa", url = url, format = format, max_characters = limit })
    text = type(page.content) == "table" and page.content.text or page.content
  end
  if type(text) ~= "string" then error("the answer has no text", 0) end
  local title = text_or_nil(page.title)
  return title and "# " .. title .. "\n\n" .. text or text
end

den.tool({
  name = "fetch",
  description = "Read a web page. Returns markdown by default.",
  parameters = {
    type = "object",
    properties = {
      url = { type = "string", description = "http or https URL" },
      format = { type = "string", enum = { "markdown", "text", "html" }, description = "Default markdown" },
      max_characters = { type = "integer", description = "Most characters to return (default 10000, at most "
        .. MAX_RESULT .. ")" },
    },
    required = { "url" },
  },
  run = function(input)
    local url, format = input.url, input.format or "markdown"
    if type(url) ~= "string" or not url:match("^https?://") then error("fetch: url must be an http(s) URL", 0) end
    local limit = math.min(input.max_characters or 10000, MAX_RESULT)
    if limit < 1 then limit = MAX_RESULT end

    local note = ""
    -- Exa has no HTML.
    if ready and not (service == "exa" and format == "html") then
      local ok, text = pcall(fetch_service, url, format, limit)
      if ok then return clip(text, limit) end
      note = "[the web service failed: " .. tostring(text) .. "; read directly]\n\n"
    end
    local ok, text = pcall(fetch_direct, url, format)
    if not ok then error(note .. "fetch: " .. tostring(text), 0) end
    return note .. clip(text, limit)
  end,
})

if not ready then return end

-- The results as {title, url, date, snippet}.
local function find(query, kind, count)
  local results = {}
  if service == "exa" then
    local answer = ask("/search", { query = query, numResults = count, category = kind == "news" and "news" or nil,
      contents = { highlights = true } })
    for i, r in ipairs(answer.results or {}) do
      local quotes = type(r.highlights) == "table" and r.highlights or {}
      results[i] = { title = r.title, url = r.url, date = r.publishedDate, snippet = quotes[1] }
    end
  else
    local answer = ask("/search", { model = "exa", query = query, search_type = kind, max_results = count })
    for i, r in ipairs(type(answer.results) == "table" and answer.results or {}) do
      results[i] = { title = r.title, url = r.url, date = r.published_at, snippet = r.snippet }
    end
  end
  return results
end

local function result_lines(i, result)
  local url = text_or_nil(result.url)
  local lines = { i .. ". " .. (text_or_nil(result.title) or url or "(no title)") }
  if url then lines[#lines + 1] = "   " .. url end
  if text_or_nil(result.date) then lines[#lines + 1] = "   " .. result.date:sub(1, 10) end
  if text_or_nil(result.snippet) then
    lines[#lines + 1] = "   " .. clip(result.snippet:gsub("%s+", " "), 300):gsub("\n\n%[cut.*$", "…")
  end
  return table.concat(lines, "\n")
end

den.tool({
  name = "search",
  description = "Search the web or the news. Returns title, URL and snippet of each result.",
  parameters = {
    type = "object",
    properties = {
      query = { type = "string" },
      search_type = { type = "string", enum = { "web", "news" }, description = "Default web" },
      max_results = { type = "integer", description = "1 to 10 (default 5)" },
    },
    required = { "query" },
  },
  run = function(input)
    if type(input.query) ~= "string" or input.query == "" then error("search: query is required", 0) end
    local count = math.max(1, math.min(input.max_results or 5, 10))
    local ok, results = pcall(find, input.query, input.search_type or "web", count)
    if not ok then error("search: " .. tostring(results), 0) end
    if #results == 0 then return "No results." end
    local out = {}
    for i, result in ipairs(results) do out[i] = result_lines(i, result) end
    return clip(table.concat(out, "\n\n"), MAX_RESULT)
  end,
})
