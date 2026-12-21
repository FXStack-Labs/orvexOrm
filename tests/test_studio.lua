-- tests/test_studio.lua
local passed, failed = 0, 0

local function check(condition, message)
    if condition then
        passed = passed + 1
        print("  ✓ " .. message)
    else
        failed = failed + 1
        print("  ✗ " .. message)
    end
end

local handler, studioCommand
-- A strong token, as `openssl rand -hex 32` prints it.
local configuredToken = "f3a9c1d27b4e8f60a5d3c9e1b7f2046a8d5c3e9f1a7b6d4c2e0f8a9b3c5d7e1f"
local convars = { orvex_studio_token = configuredToken }
local tableRows = {}

function SetHttpHandler(callback) handler = callback end
function RegisterCommand(_, callback) studioCommand = callback end
function GetConvar(name, default)
    if convars[name] ~= nil then return convars[name] end
    return default
end
function GetCurrentResourceName() return "orvexorm" end
function GetResourcePath() return "." end
-- LoadResourceFile(resource, file): the native that reads a file of a resource (from the repo root here).
local loadedFiles = {}
function LoadResourceFile(resource, file)
    loadedFiles[#loadedFiles + 1] = resource .. "/" .. file
    local handle = io.open(file, "r")
    if not handle then return nil end
    local content = handle:read("a")
    handle:close()
    return content
end
-- Studio activation primes the nonce pool in a thread; run it inline so its output is captured.
Citizen = { CreateThread = function(fn) fn() end }

json = require("tests.support.json")

-- ORM double on the MySQL dialect: records every statement the Studio sends, except
-- the information_schema introspection, answered from `knownTables` (COLUMNS rows).
-- tests/test_studio_dialects.lua runs the Studio on both dialects with the real ORM.
local Dialect = require("database.dialect")
local sentQueries = {}
local failNextWrite = false
-- What the driver reports for the next write (rows found, plan 2.0 §2.2).
local affectedRowsResult = 1

local function columnRow(name, columnType, key, extra)
    return { column_name = name, column_type = columnType, data_type = columnType:match("^%a+"),
        is_nullable = key and "NO" or "YES", column_key = key and "PRI" or "", extra = extra or "" }
end
local knownTables = {
    users = {
        columnRow("id", "int", true, "auto_increment"), columnRow("name", "varchar(64)"), columnRow("money", "double"),
        columnRow("bio", "text"), columnRow("active", "tinyint(1)"), columnRow("note", "text"), columnRow("float", "double"),
    },
    inventory = { columnRow("item_id", "int", true), columnRow("user_id", "int", true), columnRow("qty", "int") },
}

local function recordQuery(sql, params)
    sentQueries[#sentQueries + 1] = { sql = sql, params = params or {} }
end

OrvexORM = {
    getAdapter = function() return { dialect = Dialect.get("mysql") } end,
    raw = function(sql, params)
        if sql:find("information_schema.TABLES", 1, true) then return { { table_name = "users" } } end
        if sql:find("information_schema.COLUMNS", 1, true) then return knownTables[params[1]] or {} end
        recordQuery(sql, params)
        if sql:find("^SELECT %*") then return tableRows end
        return {}
    end,
    rawExec = function(sql, params)
        recordQuery(sql, params)
        if failNextWrite then
            failNextWrite = false
            error("Duplicate entry 'secret' for key 'PRIMARY'")
        end
        return affectedRowsResult
    end,
}

local function lastQuery() return sentQueries[#sentQueries] end

local function paramsContain(params, value)
    for _, param in ipairs(params) do
        if param == value then return true end
    end
    return false
end

local Logger = require("utils.logger")
local loggedEvents = {}
Logger.setSink(function(_, event) loggedEvents[#loggedEvents + 1] = event end)
require("lib.studio")

local function clearLogs() loggedEvents = {} end

local function countLogs(predicate)
    local count = 0
    for _, event in ipairs(loggedEvents) do
        if predicate(event) then count = count + 1 end
    end
    return count
end

local function headerIn(headers, name)
    for key in pairs(headers) do
        if key:lower() == name then return true end
    end
    return false
end

local NO_HOST = {}

-- Mirrors FXServer's request object: there is no req.body. The body is
-- delivered once, complete, to the callback given to req.setDataHandler,
-- and only when the request declares a Content-Length > 0 or is chunked.
local function request(path, method, headers, body, address)
    local response = { status = nil, headers = nil, body = nil, bodyRead = false }
    local requestHeaders = {}
    for name, value in pairs(headers or {}) do requestHeaders[name] = value end
    -- Browsers always send Host; NO_HOST lets a test leave it out.
    if not headerIn(requestHeaders, "host") then requestHeaders.Host = "localhost:30120" end
    if requestHeaders.Host == NO_HOST then requestHeaders.Host = nil end
    local chunked = headerIn(requestHeaders, "transfer-encoding")
    if body ~= nil and not chunked and not headerIn(requestHeaders, "content-length") then
        requestHeaders["content-length"] = tostring(#body)
    end
    local dataHandler
    handler({
        path = path,
        method = method or "GET",
        headers = requestHeaders,
        address = address or "127.0.0.1:30120",
        -- FXServer passes its functions as callable tables (function references), not
        -- Lua functions: type(req.setDataHandler) is "table" there (seen in J11).
        setDataHandler = setmetatable({}, { __call = function(_, callback)
            response.bodyRead = true
            dataHandler = callback
        end }),
        setCancelHandler = function() end,
    }, {
        writeHead = function(status, responseHeaders)
            response.status = status
            response.headers = responseHeaders
        end,
        send = function(responseBody) response.body = responseBody end,
    })
    -- FXServer calls the data handler later, on the main thread.
    if dataHandler and body ~= nil and (#body > 0 or chunked) then dataHandler(body) end
    return response
end

-- The Studio prints to the console and reads /dev/urandom through globals,
-- so these doubles replace print and io.open for the duration of one call.
-- luacheck: push ignore 121 122
local printedLines = {}
local realPrint = print
local function capturePrints(action)
    printedLines = {}
    print = function(...)
        local parts = {}
        for index = 1, select("#", ...) do parts[index] = tostring(select(index, ...)) end
        printedLines[#printedLines + 1] = table.concat(parts, " ")
    end
    local ok, err = pcall(action)
    print = realPrint
    if not ok then error(err, 0) end
    return table.concat(printedLines, "\n")
end

local realOpen = io.open
local function withoutSecureRandom(action)
    io.open = function(path, mode)
        if path == "/dev/urandom" then return nil, "unavailable" end
        return realOpen(path, mode)
    end
    local ok, err = pcall(action)
    io.open = realOpen
    if not ok then error(err, 0) end
end
-- luacheck: pop

local AUTH = { ["x-studio-token"] = configuredToken }
-- A well-formed but wrong token: only a supplied token counts toward the lockout.
local BAD_TOKEN = { ["x-studio-token"] = string.rep("b", 64) }

local function startStudio(overrides)
    studioCommand(0, { "stop" })
    convars = { orvex_studio_token = configuredToken }
    for name, value in pairs(overrides or {}) do convars[name] = value end
    studioCommand(0, {})
    clearLogs()
end

local function decodeBody(response) return json.decode(response.body) end

local function readFile(path)
    local file = assert(io.open(path, "r"))
    local content = file:read("*a")
    file:close()
    return content
end

-- ─── Inactive Studio ────────────────────────────────────────────────

print("\n== Inactive Studio ==")

clearLogs()
local inactive = request("/api/connection")
check(inactive.status == 404, "inactive Studio answers a plain 404")
check(inactive.body:find('"errorId"', 1, true) == nil, "inactive Studio does not raise an incident")
check(#loggedEvents == 0, "inactive Studio requests are not logged")
check(inactive.headers["X-Frame-Options"] == "DENY", "silent 404 denies framing like every other response")
check(inactive.headers["Referrer-Policy"] == "no-referrer", "silent 404 disables referrer leakage like every other response")
check(inactive.headers["Permissions-Policy"] ~= nil, "silent 404 carries the Permissions-Policy like every other response")
for _ = 1, 50 do request("/orvexorm/", "GET", {}, nil, "203.0.113.9:4000") end
check(#loggedEvents == 0, "flooding an inactive Studio produces no log line")

-- ─── Authentication ─────────────────────────────────────────────────

print("\n== Studio authentication ==")

startStudio()

local denied = request("/api/connection", "GET", {}, nil, "127.0.0.1:30121")
check(denied.status == 403, "missing token is rejected")
check(denied.headers["Retry-After"] == nil, "a 403 carries no Retry-After")
check(denied.headers["Permissions-Policy"] ~= nil, "an error response carries the Permissions-Policy")

local authorized = request("/api/connection", "GET", AUTH)
check(authorized.status == 200, "configured token is accepted in the header")
check(authorized.headers["X-Content-Type-Options"] == "nosniff", "API sets nosniff")
check(authorized.headers["X-Frame-Options"] == "DENY", "API denies framing")
check(authorized.headers["X-Correlation-Id"] ~= nil, "API returns a correlation ID")
check(authorized.headers["Permissions-Policy"] ~= nil, "API responses carry the Permissions-Policy")

local capitalised = request("/api/connection", "GET", { ["X-Studio-Token"] = configuredToken })
check(capitalised.status == 200, "header name is accepted regardless of case")

local queryOnApi = request("/api/connection?token=" .. configuredToken, "GET")
check(queryOnApi.status == 403, "query-string token is refused on API routes")

local page = request("/?token=" .. configuredToken, "GET")
check(page.status == 200, "initial token URL loads Studio")
local pageFromResource = false
for _, loaded in ipairs(loadedFiles) do pageFromResource = pageFromResource or loaded == "orvexorm/studio.html" end
check(pageFromResource and page.body:find("{{NONCE}}", 1, true) == nil and page.body:find("<script nonce=", 1, true) ~= nil,
    "the page is read with LoadResourceFile(orvexorm, studio.html), the native for a resource's files")
check(page.headers["Referrer-Policy"] == "no-referrer", "Studio disables referrer leakage")

local headerPage = request("/", "GET", AUTH)
check(headerPage.status == 200, "Studio page also accepts the header token")

local wrongToken = request("/api/connection", "GET", { ["x-studio-token"] = string.rep("b", 32) })
check(wrongToken.status == 403, "wrong token is rejected")

-- ─── Content Security Policy ────────────────────────────────────────

print("\n== Studio Content Security Policy ==")

startStudio()

local csp = page.headers["Content-Security-Policy"]
local scriptSrc = csp:match("script%-src ([^;]*)") or ""
check(csp:find("frame%-ancestors 'none'") ~= nil, "Studio forbids framing")
check(scriptSrc ~= "" and not scriptSrc:find("unsafe%-inline"), "script-src no longer allows 'unsafe-inline'")

local firstLoad = request("/?token=" .. configuredToken, "GET")
local secondLoad = request("/?token=" .. configuredToken, "GET")
local nonce = firstLoad.headers["Content-Security-Policy"]:match("'nonce%-([%w%+/=_%-]+)'")
local otherNonce = secondLoad.headers["Content-Security-Policy"]:match("'nonce%-([%w%+/=_%-]+)'")
check(nonce ~= nil and #nonce >= 22, "script-src carries a strong nonce")
check(nonce ~= otherNonce, "a fresh nonce is generated on every page load")
check(nonce and firstLoad.body:find('<script nonce="' .. nonce .. '">', 1, true) ~= nil, "page script carries the CSP nonce")
check(nonce and firstLoad.body:find('<style nonce="' .. nonce .. '">', 1, true) ~= nil, "page stylesheet carries the CSP nonce")
check(not firstLoad.body:find("{{NONCE}}", 1, true), "nonce placeholder is fully substituted")
local styleSrc = csp:match("style%-src ([^;]*)") or ""
check(styleSrc:find("'nonce%-") ~= nil and not styleSrc:find("unsafe%-inline"), "style-src no longer allows 'unsafe-inline'")

-- ─── Frontend hardening (static) ────────────────────────────────────

print("\n== Studio frontend hardening ==")

local html = readFile("studio.html")
local inlineHandler = html:match("[%s\"']on%a+%s*=%s*[\"']")
check(inlineHandler == nil, "studio.html has no inline event handler attribute" .. (inlineHandler and (" (found " .. inlineHandler .. ")") or ""))
check(not html:find("javascript:", 1, true), "studio.html has no javascript: URL")
local _, scriptTags = html:gsub("<script", "")
check(scriptTags == 1, "studio.html has a single script block")
check(html:find('<script nonce="{{NONCE}}">', 1, true) ~= nil, "studio.html script block is nonce-tagged")
check(html:find('<style nonce="{{NONCE}}">', 1, true) ~= nil, "studio.html style block is nonce-tagged")
check(not html:find('style="', 1, true), "studio.html has no inline style attribute")
check(not html:find("esc(", 1, true), "studio.html renders database values with textContent, not esc()-escaped HTML")
check(not html:find("innerHTML = html", 1, true), "data grid and schema view are not assembled from HTML strings")
check(not html:find("innerHTML = `", 1, true), "no template literal is parsed as markup")
check(not html:find([[value="' + esc]], 1, true), "edit form no longer builds value attributes from strings")
check(not html:find("insertAdjacentHTML", 1, true), "modals are no longer assembled with insertAdjacentHTML")
-- Accessibility markup (WCAG 2.1 AA review): a skip link to a focusable main, live regions,
-- a busy grid while rows load, named action columns, and messages for every request reason.
check(html:find('<a class="skip-link" href="#mainArea">', 1, true) ~= nil, "studio.html has a skip link to the main area")
check(html:find('<main class="main" id="mainArea" tabindex="-1">', 1, true) ~= nil,
    "the skip link target is a focusable <main>")
check(html:find('role="status"', 1, true) ~= nil and html:find('role="alert"', 1, true) ~= nil,
    "studio.html announces status and errors through live regions")
check(html:find("setAttribute('aria-busy', 'true')", 1, true) ~= nil, "the grid is marked busy while rows load")
local _, busyClears = html:gsub("removeAttribute%('aria%-busy'%)", "")
check(busyClears >= 2, "aria-busy is cleared once rows render and when loading fails")
check(html:find("scope: 'col'", 1, true) ~= nil, "data table headers carry scope=col")
check(html:find("'sr-only' }, 'Actions'", 1, true) ~= nil, "the actions column has a screen-reader name")
for _, reason in ipairs({ "MALFORMED_JSON", "BODY_TOO_LARGE", "URI_TOO_LONG" }) do
    check(html:find(reason .. ":", 1, true) ~= nil, ("studio.html has a message for reason %s"):format(reason))
end

-- ─── Network allowlist ──────────────────────────────────────────────

print("\n== Studio network allowlist ==")

startStudio()
check(request("/api/connection", "GET", AUTH, nil, "127.0.0.1:5000").status == 200, "loopback IPv4 is allowed by default")
check(request("/api/connection", "GET", AUTH, nil, "[::1]:5000").status == 200, "loopback IPv6 is allowed by default")
check(request("/api/connection", "GET", AUTH, nil, "::ffff:127.0.0.1:5000").status == 200, "IPv4-mapped loopback is allowed by default")
clearLogs()
local remote = request("/api/connection", "GET", AUTH, nil, "198.51.100.7:5000")
check(remote.status == 404, "remote address is refused by default even with a valid token")
check(#loggedEvents == 0, "refused remote addresses are not logged")
for _ = 1, 10 do request("/api/connection", "GET", {}, nil, "198.51.100.7:5000") end
check(request("/api/connection", "GET", AUTH, nil, "127.0.0.1:5000").status == 200, "refused remote attempts do not lock out allowed hosts")

startStudio({ orvex_studio_allow = "127.0.0.1, 10.0.0.0/8 192.168.1.20" })
check(request("/api/connection", "GET", AUTH, nil, "10.42.1.3:5000").status == 200, "CIDR range in the allowlist is honoured")
check(request("/api/connection", "GET", AUTH, nil, "192.168.1.20:5000").status == 200, "exact address in the allowlist is honoured")
check(request("/api/connection", "GET", AUTH, nil, "11.0.0.1:5000").status == 404, "address outside the allowlist is refused")
check(request("/api/connection", "GET", AUTH, nil, "[::1]:5000").status == 404, "custom allowlist replaces the default")

startStudio({ orvex_studio_allow = "*" })
check(request("/api/connection", "GET", AUTH, nil, "198.51.100.7:5000").status == 200, "'*' explicitly allows every address")

-- ─── Request validation ─────────────────────────────────────────────

print("\n== Studio request validation ==")

startStudio()

local malformed = request("/api/tables/users/rows", "POST", AUTH, "not-json")
check(malformed.status == 400, "malformed JSON is a 400 Bad Request")
check(decodeBody(malformed).error.reason == "MALFORMED_JSON", "malformed JSON names its reason")

local oversized = request("/api/tables/users/rows", "POST", AUTH, string.rep("x", 1024 * 1024 + 1))
check(oversized.status == 413, "oversized body is a 413 before decoding")
check(decodeBody(oversized).error.reason == "BODY_TOO_LARGE", "oversized body names its reason")

local longPath = request("/api/" .. string.rep("a", 2100), "GET", AUTH)
check(longPath.status == 414, "an oversized request path is a 414")
check(decodeBody(longPath).error.reason == "URI_TOO_LONG", "an oversized path names its reason")

local invalidPage = request("/api/tables/users/rows?page=-1", "GET", AUTH)
check(invalidPage.status == 422, "invalid pagination is rejected")

-- ─── Request body delivery (FXServer setDataHandler) ────────────────

print("\n== Studio request body delivery ==")

startStudio()

local delivered = request("/api/tables/users/rows", "POST", AUTH, json.encode({ name = "bob" }))
check(delivered.status == 200 and delivered.bodyRead, "the body is read through req.setDataHandler")

local forbiddenWrite = request("/api/tables/users/rows", "POST", { ["x-studio-token"] = "wrong" }, json.encode({ name = "x" }))
check(forbiddenWrite.status == 403 and not forbiddenWrite.bodyRead, "a bad token is rejected before the body is read")

local declaredTooLarge = request("/api/tables/users/rows", "POST",
    { ["x-studio-token"] = configuredToken, ["Content-Length"] = tostring(1024 * 1024 + 1) }, "{}")
check(declaredTooLarge.status == 413 and not declaredTooLarge.bodyRead, "a declared Content-Length over 1 MiB is rejected without reading the body")

local chunkedTooLarge = request("/api/tables/users/rows", "POST",
    { ["x-studio-token"] = configuredToken, ["Transfer-Encoding"] = "chunked" }, string.rep("x", 1024 * 1024 + 1))
check(chunkedTooLarge.status == 413, "a delivered body over 1 MiB is rejected before decoding")

sentQueries = {}
local chunkedInsert = request("/api/tables/users/rows", "POST",
    { ["x-studio-token"] = configuredToken, ["Transfer-Encoding"] = "chunked" }, json.encode({ name = "chunk" }))
check(chunkedInsert.status == 200 and #sentQueries == 1, "a chunked body is decoded once delivered")

local emptyDelete = request("/api/tables/users/rows", "DELETE", AUTH)
check(emptyDelete.status == 422 and not emptyDelete.bodyRead, "a request without a body answers without waiting for one")

-- ─── Bound values must be JSON scalars ──────────────────────────────

print("\n== Studio bound value types ==")

sentQueries = {}
check(request("/api/tables/users/rows", "POST", AUTH, json.encode({ name = { nested = "x" } })).status == 422,
    "insert rejects an object value")
check(request("/api/tables/users/rows", "POST", AUTH, json.encode({ name = { 1, 2 } })).status == 422,
    "insert rejects an array value")
check(request("/api/tables/users/rows", "PUT", AUTH, json.encode({ pk = "id", pkValue = 1, data = { name = { a = 1 } } })).status == 422,
    "update rejects an object value in data")
check(request("/api/tables/users/rows", "PUT", AUTH, json.encode({ pk = "id", pkValue = { 1, 2 }, data = { name = "x" } })).status == 422,
    "update rejects an array primary key value")
check(request("/api/tables/users/rows", "PUT", AUTH, json.encode({ pk = "id", pkValue = 1, data = { 1, 2 } })).status == 422,
    "update rejects data that is not an object of columns")
check(request("/api/tables/users/rows", "DELETE", AUTH, json.encode({ pk = "id", pkValue = { id = 1 } })).status == 422,
    "delete rejects an object primary key value")
check(#sentQueries == 0, "rejected non-scalar values send no query")

sentQueries = {}
local scalars = request("/api/tables/users/rows", "POST", AUTH, json.encode({ name = "a", money = 1.5, active = false }))
check(scalars.status == 200 and paramsContain(lastQuery().params, false), "strings, numbers and booleans are accepted")

-- ─── Rate limiting and lockout ──────────────────────────────────────

print("\n== Studio rate limiting ==")

startStudio({ orvex_studio_allow = "127.0.0.0/8" })

local limited
for _ = 1, 121 do
    limited = request("/api/connection", "GET", {}, nil, "127.0.0.3:30120")
end
check(limited.status == 429, "per-address request limit is enforced")
local limitedRetry = tonumber(limited.headers["Retry-After"])
check(limitedRetry ~= nil and limitedRetry >= 1 and limitedRetry <= 60,
    "a rate-limited 429 says when the window reopens (Retry-After " .. tostring(limited.headers["Retry-After"]) .. ")")
check(limited.headers["Cache-Control"] == "no-store" and limited.headers["Content-Security-Policy"] ~= nil,
    "a 429 carries the security headers")
for _ = 1, 20 do request("/api/connection", "GET", {}, nil, "127.0.0.3:30120") end
local rateLogs = countLogs(function(event) return event.errorCode == "RATE_LIMITED" end)
check(rateLogs == 1, "rate-limited rejections are logged once per window (got " .. rateLogs .. ")")
check(request("/api/connection", "GET", AUTH, nil, "127.0.0.3:30120").status == 200,
    "a valid token is not held back by the unauthenticated rate limit")

clearLogs()
local unauthenticated
for _ = 1, 125 do
    unauthenticated = request("/api/connection", "GET", BAD_TOKEN, nil, "127.0.0.4:30120")
end
check(unauthenticated.status == 429, "repeated bad tokens end in a 429 (the lockout engages after 5)")
local forbiddenLogs = countLogs(function(event) return event.errorCode == "FORBIDDEN" end)
check(forbiddenLogs <= 5, "bad-token rejections stop being logged once the address is locked out (got " .. forbiddenLogs .. ")")

-- One bad token after the window is full: no lockout yet, so only the rate limit can refuse it.
clearLogs()
for _ = 1, 120 do request("/api/connection", "GET", {}, nil, "127.0.0.9:30120") end
local overLimit = request("/api/connection", "GET", BAD_TOKEN, nil, "127.0.0.9:30120")
local rateExceededLogs = countLogs(function(event) return event.technicalMessage == "Studio request rate exceeded" end)
local lockoutLogsBefore = countLogs(function(event) return event.technicalMessage == "Studio token lockout" end)
check(overLimit.status == 429 and rateExceededLogs == 1 and lockoutLogsBefore == 0,
    "rate limit applies before token validation (got " .. tostring(overLimit.status) .. ", " .. rateExceededLogs .. " rate log)")

clearLogs()
for _ = 1, 5 do request("/api/connection", "GET", BAD_TOKEN, nil, "127.0.0.5:30120") end
local lockedOut = request("/api/connection", "GET", {}, nil, "127.0.0.5:30120")
check(lockedOut.status == 429, "address is locked out after 5 bad tokens")
local lockoutRetry = tonumber(lockedOut.headers["Retry-After"])
check(lockoutRetry ~= nil and lockoutRetry > 60 and lockoutRetry <= 300,
    "a lockout 429 says when the lockout ends (Retry-After " .. tostring(lockedOut.headers["Retry-After"]) .. ")")
for _ = 1, 10 do request("/api/connection", "GET", {}, nil, "127.0.0.5:30120") end
local lockoutLogs = countLogs(function(event) return event.technicalMessage == "Studio token lockout" end)
check(lockoutLogs == 1, "lockout rejections are logged once (got " .. lockoutLogs .. ")")
check(request("/api/connection", "GET", AUTH, nil, "127.0.0.5:30120").status == 429,
    "a locked-out address cannot tell a valid token from a wrong one")
check(request("/api/connection", "GET", BAD_TOKEN, nil, "127.0.0.5:30120").status == 429,
    "a valid token does not lift the lockout for guesses")
check(request("/api/connection", "GET", AUTH, nil, "127.0.0.6:30120").status == 200, "lockout is per address")

-- Token-less requests can fill the rate limit; header guesses sent while it
-- holds must still count, or the lockout never engages.
for _ = 1, 121 do request("/api/connection", "GET", {}, nil, "127.0.0.8:30120") end
for _ = 1, 5 do request("/api/connection", "GET", BAD_TOKEN, nil, "127.0.0.8:30120") end
check(request("/api/connection", "GET", AUTH, nil, "127.0.0.8:30120").status == 429,
    "header guesses sent while rate-limited still fill the lockout")

-- A reload after the page dropped the token from the URL sends no token:
-- that is not a guess, so it must not fill the brute-force counter.
local reload
for _ = 1, 6 do reload = request("/", "GET", {}, nil, "127.0.0.7:30120") end
check(reload.status == 403, "a token-less reload still answers 403")
check(request("/api/connection", "GET", {}, nil, "127.0.0.7:30120").status == 403,
    "token-less requests do not count toward the lockout")

-- ─── Writes: insert, update, delete ─────────────────────────────────

print("\n== Studio writes ==")

startStudio()

sentQueries = {}
local inserted = request("/api/tables/users/rows", "POST", AUTH, json.encode({ name = "bob", money = 5 }))
check(inserted.status == 200, "insert succeeds")
local insertSql = lastQuery().sql
check(insertSql:find("^INSERT INTO `users` %(") ~= nil, "insert targets the quoted table")
check(insertSql:find("`name`", 1, true) and insertSql:find("`money`", 1, true), "insert lists the quoted columns")
check(insertSql:find("VALUES (?, ?)", 1, true) ~= nil, "insert binds values as placeholders")
check(paramsContain(lastQuery().params, "bob") and paramsContain(lastQuery().params, 5), "insert passes the values as parameters")
check(decodeBody(inserted).insertId == 1, "insert returns the driver's insert id")

sentQueries = {}
local unsafeColumn = request("/api/tables/users/rows", "POST", AUTH, json.encode({ name = "eve", ["name`); DROP TABLE users; --"] = 1 }))
check(unsafeColumn.status == 422 and #sentQueries == 0, "insert rejects a column name that is not a plain identifier")

sentQueries = {}
local unsafeUpdateColumn = request("/api/tables/users/rows", "PUT", AUTH,
    json.encode({ pk = "id", pkValue = 1, data = { name = "eve", ["first-name"] = "x" } }))
check(unsafeUpdateColumn.status == 422 and #sentQueries == 0, "update rejects a column name instead of silently dropping it")

sentQueries = {}
local nullInsert = request("/api/tables/users/rows", "POST", AUTH, json.encode({ data = { name = "kim" }, nulls = { "bio" } }))
check(nullInsert.status == 200, "insert accepts explicit NULL columns")
check(lastQuery().sql == "INSERT INTO `users` (`name`, `bio`) VALUES (?, NULL)", "insert writes NULL literally for listed columns")
check(#lastQuery().params == 1 and lastQuery().params[1] == "kim", "NULL columns bind no value")

sentQueries = {}
local nullUpdate = request("/api/tables/users/rows", "PUT", AUTH, json.encode({ pk = "id", pkValue = 4, data = {}, nulls = { "bio" } }))
check(nullUpdate.status == 200, "update can set a column back to NULL")
check(lastQuery().sql == "UPDATE `users` SET `bio` = NULL WHERE `id` = ? LIMIT 1", "update writes col = NULL without a bound value")
check(#lastQuery().params == 1 and lastQuery().params[1] == 4, "the NULL update binds only the primary key")

sentQueries = {}
check(request("/api/tables/users/rows", "PUT", AUTH, json.encode({ pk = "id", pkValue = 4, data = {}, nulls = { "bio`; --" } })).status == 422,
    "an unsafe NULL column name is rejected")
check(request("/api/tables/users/rows", "PUT", AUTH, json.encode({ pk = "id", pkValue = 4, data = {}, nulls = { bio = true } })).status == 422,
    "nulls must be a list of column names")
check(request("/api/tables/users/rows", "PUT", AUTH, json.encode({ pk = "id", pkValue = 4, data = { bio = "x" }, nulls = { "bio" } })).status == 422,
    "a column cannot be both set and NULL")
check(request("/api/tables/users/rows", "PUT", AUTH, json.encode({ pk = "id", pkValue = 4, data = {}, nulls = { "bio", "bio" } })).status == 422,
    "a column listed twice in nulls is refused on update")
check(request("/api/tables/users/rows", "POST", AUTH, json.encode({ data = { name = "kim" }, nulls = { "bio", "bio" } })).status == 422,
    "a column listed twice in nulls is refused on insert")
-- JSON null decodes to nil: whatever border # picks, a hole is refused, never a partial write.
for _, rawNulls in ipairs({ '["bio",null,"name","note","money"]', '["bio",null,"note"]', '[null,"bio"]' }) do
    check(request("/api/tables/users/rows", "PUT", AUTH, '{"pk":"id","pkValue":4,"data":{},"nulls":' .. rawNulls .. '}').status == 422,
        "a null inside nulls is refused: " .. rawNulls)
end
check(#sentQueries == 0, "rejected NULL writes send no query")

sentQueries = {}
local noColumns = request("/api/tables/users/rows", "POST", AUTH, json.encode({ ["a b"] = 1 }))
check(noColumns.status == 422 and #sentQueries == 0, "insert with no valid column is rejected before any query")

local badTable = request("/api/tables/us%60ers;/rows", "POST", AUTH, json.encode({ name = "x" }))
check(badTable.status == 422, "an unsafe table name is rejected")

sentQueries = {}
local updated = request("/api/tables/users/rows", "PUT", AUTH, json.encode({ pk = "id", pkValue = 3, data = { name = "zed" } }))
check(updated.status == 200, "update succeeds")
check(lastQuery().sql == "UPDATE `users` SET `name` = ? WHERE `id` = ? LIMIT 1", "update builds a parameterised statement on the primary key")
check(lastQuery().params[1] == "zed" and lastQuery().params[2] == 3, "update binds the new value then the primary key")
check(decodeBody(updated).affectedRows == 1, "update returns the affected rows")

sentQueries = {}
check(request("/api/tables/users/rows", "PUT", AUTH, json.encode({ pk = "id", data = { name = "x" } })).status == 422,
    "update without a primary key value is rejected")
check(request("/api/tables/users/rows", "PUT", AUTH, json.encode({ pk = "id = id OR 1", pkValue = 1, data = { name = "x" } })).status == 422,
    "update with an unsafe primary key column is rejected")
check(request("/api/tables/users/rows", "PUT", AUTH, json.encode({ pk = "id", pkValue = 1 })).status == 422,
    "update without data is rejected")
check(#sentQueries == 0, "rejected updates send no query")

sentQueries = {}
local deleted = request("/api/tables/users/rows", "DELETE", AUTH, json.encode({ pk = "id", pkValue = 7 }))
check(deleted.status == 200, "delete succeeds")
check(lastQuery().sql == "DELETE FROM `users` WHERE `id` = ? LIMIT 1", "delete removes at most one row by primary key")
check(lastQuery().params[1] == 7, "delete binds the primary key value")

sentQueries = {}
check(request("/api/tables/users/rows", "DELETE", AUTH, json.encode({ pk = "id" })).status == 422,
    "delete without a primary key value is rejected")
check(request("/api/tables/users/rows", "DELETE", AUTH, "").status == 422, "delete without a body is rejected")
check(#sentQueries == 0, "rejected deletes send no query")

-- Composite primary keys: every key part must reach the WHERE clause.
sentQueries = {}
local compositeUpdate = request("/api/tables/inventory/rows", "PUT", AUTH,
    json.encode({ pk = { user_id = 1, item_id = 2 }, data = { qty = 3 } }))
check(compositeUpdate.status == 200, "update accepts a composite primary key")
check(lastQuery().sql == "UPDATE `inventory` SET `qty` = ? WHERE `item_id` = ? AND `user_id` = ? LIMIT 1",
    "update matches every part of a composite key")
check(lastQuery().params[1] == 3 and lastQuery().params[2] == 2 and lastQuery().params[3] == 1,
    "update binds the value then each key part in column order")

sentQueries = {}
local compositeDelete = request("/api/tables/inventory/rows", "DELETE", AUTH, json.encode({ pk = { user_id = 1, item_id = 2 } }))
check(compositeDelete.status == 200, "delete accepts a composite primary key")
check(lastQuery().sql == "DELETE FROM `inventory` WHERE `item_id` = ? AND `user_id` = ? LIMIT 1",
    "delete matches every part of a composite key")
check(lastQuery().params[1] == 2 and lastQuery().params[2] == 1, "delete binds each key part in column order")

sentQueries = {}
check(request("/api/tables/users/rows", "DELETE", AUTH, json.encode({ pk = { ["id = id OR 1"] = 1 } })).status == 422,
    "a composite key with an unsafe column is rejected")
check(request("/api/tables/users/rows", "DELETE", AUTH, json.encode({ pk = { id = { 1 } } })).status == 422,
    "a composite key part must be a scalar")
check(request("/api/tables/users/rows", "DELETE", AUTH, json.encode({ pk = {} })).status == 422,
    "an empty composite key is rejected")
check(request("/api/tables/inventory/rows", "DELETE", AUTH, json.encode({ pk = { item_id = 2 } })).status == 422,
    "a partial composite key is refused: the server checks the primary key")
check(request("/api/tables/users/rows", "DELETE", AUTH, json.encode({ pk = "name", pkValue = "bob" })).status == 422,
    "a column outside the primary key is refused as key")
check(#sentQueries == 0, "rejected composite keys send no query")

clearLogs()
failNextWrite = true
local failedWrite = request("/api/tables/users/rows", "POST", AUTH, json.encode({ name = "dup" }))
check(failedWrite.status == 500, "a database failure answers 500")
check(not failedWrite.body:find("secret", 1, true), "the database error text is not sent to the browser")
check(decodeBody(failedWrite).error.errorId ~= nil, "a database failure returns an errorId")
check(countLogs(function(event) return event.errorCode == "INTERNAL_ERROR" end) == 1, "a database failure is logged once")

check(request("/api/nothing-here", "GET", AUTH).status == 404, "an unknown API route answers 404")

-- ─── Reads: filters and sorting ─────────────────────────────────────

print("\n== Studio reads ==")

sentQueries = {}
request("/api/tables/users/rows?filter_col=name&filter_op=LIKE&filter_val=bo&sort=money&dir=desc&page=2&perPage=10", "GET", AUTH)
local select = sentQueries[1]
check(select.sql == "SELECT * FROM `users` WHERE `name` LIKE ? ESCAPE '!' ORDER BY `money` DESC LIMIT ? OFFSET ?",
    "filter, sort and pagination build one parameterised SELECT")
check(select.params[1] == "%bo%" and select.params[2] == 10 and select.params[3] == 10, "LIKE is wrapped in % and the page becomes an offset")

sentQueries = {}
request("/api/tables/users/rows?filter_col=name&filter_op=LIKE&filter_val=50%25_off!", "GET", AUTH)
check(sentQueries[1].params[1] == "%50!%!_off!!%", "the LIKE search escapes % _ and ! : the text matches literally")

sentQueries = {}
check(request("/api/tables/users/rows?filter_col=name&filter_op=;DROP", "GET", AUTH).status == 422,
    "an unknown filter operator is rejected instead of returning unfiltered rows")
check(request("/api/tables/users/rows?filter_col=na;me&filter_op==", "GET", AUTH).status == 422,
    "an unsafe filter column is rejected")
check(request("/api/tables/users/rows?sort=money;--", "GET", AUTH).status == 422, "an unsafe sort column is rejected")
check(#sentQueries == 0, "rejected reads send no query")

sentQueries = {}
request("/api/tables/users/rows?filter_col=name&filter_op=IS%20NULL", "GET", AUTH)
check(sentQueries[1].sql == "SELECT * FROM `users` WHERE `name` IS NULL LIMIT ? OFFSET ?", "IS NULL filters bind no value")

check(request("/api/tables/ghost/schema", "GET", AUTH).status == 404, "the schema of a missing table answers 404")
local described = request("/api/tables/users/schema", "GET", AUTH)
check(described.status == 200 and decodeBody(described).schema[1].name == "id", "the schema lists the introspected columns")
check(described.status == 200 and decodeBody(described).primaryKey[1] == "id", "the schema names the primary key")

sentQueries = {}
request("/api/tables/users/rows?perPage=1000", "GET", AUTH)
check(sentQueries[1].params[1] == 100, "page size is capped at 100")

local tables = decodeBody(request("/api/tables", "GET", AUTH))
check(tables.tables[1] == "users", "the table list is read from information_schema")

-- ─── Session expiry and lockout expiry (controlled clock) ───────────

print("\n== Studio session and lockout expiry ==")

local realTime = os.time
local now = realTime()
os.time = function(t) if t then return realTime(t) end return now end

startStudio()
now = now + 1799
check(request("/api/connection", "GET", AUTH).status == 200, "the session is valid until its 30-minute lifetime")
now = now + 1
local expired = request("/api/connection", "GET", AUTH)
check(expired.status == 401, "the session expires after 30 minutes")
check(request("/api/connection", "GET", AUTH).status == 404, "an expired Studio stops answering like an inactive one")

startStudio()
for _ = 1, 5 do request("/api/connection", "GET", BAD_TOKEN, nil, "127.0.0.1:1") end
check(request("/api/connection", "GET", {}).status == 429, "the address is locked out after 5 bad tokens")
local lockoutStart = request("/api/connection", "GET", {})
check(lockoutStart.headers["Retry-After"] == "300", "Retry-After counts the whole lockout (got "
    .. tostring(lockoutStart.headers["Retry-After"]) .. ")")
now = now + 299
local lockoutEnd = request("/api/connection", "GET", {})
check(lockoutEnd.status == 429, "the lockout lasts 5 minutes")
check(lockoutEnd.headers["Retry-After"] == "1", "Retry-After counts down to the end of the lockout")
now = now + 1
check(request("/api/connection", "GET", {}).status == 403, "the lockout lifts after 5 minutes")
for _ = 1, 4 do request("/api/connection", "GET", BAD_TOKEN, nil, "127.0.0.1:1") end
check(request("/api/connection", "GET", AUTH).status == 200, "a valid token still answers after 4 bad ones")
for _ = 1, 4 do request("/api/connection", "GET", BAD_TOKEN, nil, "127.0.0.1:1") end
check(request("/api/connection", "GET", {}).status == 403, "a successful login resets the failure count")

print("\n== Studio bounded address stores ==")

local function fakeAddress(index)
    return ("10.%d.%d.%d:1"):format(index // 65536, (index // 256) % 256, index % 256)
end

startStudio({ orvex_studio_allow = "*" })
for _ = 1, 5 do request("/api/connection", "GET", BAD_TOKEN, nil, "198.51.100.1:1") end
for _ = 1, 121 do request("/api/connection", "GET", {}, nil, "198.51.100.2:1") end
for index = 1, 2100 do request("/api/connection", "GET", BAD_TOKEN, nil, fakeAddress(index)) end
check(request("/api/connection", "GET", {}, nil, "198.51.100.1:1").status == 429,
    "cycling 2100 addresses does not wipe an active lockout")
check(request("/api/connection", "GET", {}, nil, "198.51.100.2:1").status == 429,
    "cycling 2100 addresses does not wipe an exceeded rate window")

startStudio({ orvex_studio_allow = "*" })
for _ = 1, 5 do request("/api/connection", "GET", BAD_TOKEN, nil, "198.51.100.1:1") end
now = now + 300
for index = 1, 2100 do request("/api/connection", "GET", BAD_TOKEN, nil, fakeAddress(index)) end
for _ = 1, 4 do request("/api/connection", "GET", BAD_TOKEN, nil, fakeAddress(2100)) end
check(request("/api/connection", "GET", {}, nil, fakeAddress(2100)).status == 429,
    "new addresses are still tracked once the stores are full")

os.time = realTime
studioCommand(0, { "stop" })

-- ─── Configured token strength ──────────────────────────────────────

print("\n== Studio configured token strength ==")

local function activationOutput(token)
    studioCommand(0, { "stop" })
    convars = { orvex_studio_token = token }
    return capturePrints(function() studioCommand(0, {}) end)
end

for label, weakToken in pairs({
    ["32 identical characters"] = string.rep("a", 32),
    ["a short token"] = "short-token",
    ["a repeated short pattern"] = string.rep("ab12", 16),
}) do
    local output = activationOutput(weakToken)
    check(request("/api/connection", "GET", { ["x-studio-token"] = weakToken }).status == 404,
        "Studio refuses to start with " .. label)
    check(output:find("openssl rand -hex 32", 1, true) ~= nil, "the refusal for " .. label .. " explains how to generate a token")
end

for label, strongToken in pairs({
    ["hex"] = configuredToken,
    ["base64"] = "q8Vn3ZkP0xR7tLw2Yb9cJ4mHs6Ea1UdFgKiOpNrTvXy=",
}) do
    activationOutput(strongToken)
    check(request("/api/connection", "GET", { ["x-studio-token"] = strongToken }).status == 200,
        "a random " .. label .. " token is accepted")
end

-- ─── Console banner ─────────────────────────────────────────────────

print("\n== Studio console banner ==")

local banner = activationOutput(configuredToken)
check(banner:find("reverse proxy", 1, true) ~= nil and banner:find("127.0.0.1", 1, true) ~= nil,
    "the banner warns that a same-host reverse proxy makes every client look like 127.0.0.1")
check(banner:find("?token=" .. configuredToken, 1, true) ~= nil, "the banner still prints the URL with its token")
check(banner:find("txAdmin", 1, true) ~= nil and banner:find("log files", 1, true) ~= nil,
    "the banner warns that the console output may be mirrored to txAdmin and log files")
check(banner:find("http://localhost:30120/orvexorm/", 1, true) ~= nil, "without netPort, the URL names FXServer's default port")

studioCommand(0, { "stop" })
convars = { orvex_studio_token = configuredToken, netPort = "30130" }
local otherPort = capturePrints(function() studioCommand(0, {}) end)
check(otherPort:find("http://localhost:30130/orvexorm/", 1, true) ~= nil, "the URL names the server's port (netPort)")
check(otherPort:find("ssh -L 30130:127.0.0.1:30130", 1, true) ~= nil, "and so does the SSH tunnel hint")

-- ─── CSP nonce without a secure random source ───────────────────────

print("\n== Studio CSP nonce without /dev/urandom ==")

local NONCE_WARNING = "CSP nonce is weaker on this host"
local function countOccurrences(text, needle)
    local count, position = 0, 1
    while true do
        local found = text:find(needle, position, true)
        if not found then return count end
        count, position = count + 1, found + #needle
    end
end
local function nonceOf(response)
    return (response.headers["Content-Security-Policy"] or ""):match("'nonce%-(%x+)'")
end

local secureActivation = activationOutput(configuredToken)
check(countOccurrences(secureActivation, NONCE_WARNING) == 0, "no nonce warning when /dev/urandom is available")

local fallbackPages = {}
local fallbackOutput = capturePrints(function()
    withoutSecureRandom(function()
        studioCommand(0, { "stop" })
        convars = { orvex_studio_token = configuredToken }
        studioCommand(0, {})
        for index = 1, 3 do fallbackPages[index] = request("/?token=" .. configuredToken, "GET") end
    end)
end)
check(fallbackPages[1].status == 200, "the page is still served without /dev/urandom")
check(nonceOf(fallbackPages[1]) ~= nil and #nonceOf(fallbackPages[1]) == 32, "the fallback nonce is 128 bits of hex")
check(nonceOf(fallbackPages[1]) ~= nonceOf(fallbackPages[2]), "the fallback nonce changes on every page load")
check(fallbackPages[1].body:find('<script nonce="' .. nonceOf(fallbackPages[1]) .. '">', 1, true) ~= nil,
    "the fallback nonce is substituted into the page")
check(countOccurrences(fallbackOutput, NONCE_WARNING) == 1, "the weaker-nonce warning is printed once, at activation")
check(fallbackOutput:find("no HTML injection sink", 1, true) ~= nil, "the warning explains why the page stays safe")

local noTokenOutput = capturePrints(function()
    withoutSecureRandom(function()
        studioCommand(0, { "stop" })
        convars = {}
        studioCommand(0, {})
    end)
end)
check(request("/api/connection", "GET", AUTH).status == 404, "without /dev/urandom an unconfigured token still refuses activation")
check(noTokenOutput:find("openssl rand -hex 32", 1, true) ~= nil, "the token refusal still explains how to configure one")

-- ─── CSP nonce from the driver's secure RNG ─────────────────────────

print("\n== Studio CSP nonce from the driver ==")

-- Without /dev/urandom (Windows), activation fills the nonce pool from the driver's node:crypto.
local realGetAdapter = OrvexORM.getAdapter
local function activateWithDriver(driver)
    OrvexORM.getAdapter = function() return { dialect = Dialect.get("mysql"), driver = driver } end
    local pages = {}
    local output = capturePrints(function()
        withoutSecureRandom(function()
            studioCommand(0, { "stop" })
            convars = { orvex_studio_token = configuredToken }
            studioCommand(0, {})
            pages[1] = request("/?token=" .. configuredToken, "GET")
        end)
    end)
    OrvexORM.getAdapter = realGetAdapter
    return output, pages[1]
end

local unreachableOutput = activateWithDriver({ randomBytes = function() error("driver unreachable") end })
check(countOccurrences(unreachableOutput, NONCE_WARNING) == 1 and not unreachableOutput:find("secure RNG", 1, true),
    "a driver that cannot provide randomness leaves the weaker-nonce warning")

local requestedBytes
local driverOutput, driverPage = activateWithDriver({ randomBytes = function(_, byteCount)
    requestedBytes = byteCount
    return string.rep("5a", byteCount)
end })
check(driverOutput:find("secure RNG", 1, true) ~= nil, "without /dev/urandom the nonce pool is filled from the driver's secure RNG")
check(countOccurrences(driverOutput, NONCE_WARNING) == 0, "no weaker-nonce warning once the driver filled the pool")
check(math.type(requestedBytes) == "integer" and requestedBytes >= 16, "the driver is asked for whole bytes, at least one nonce")
check(nonceOf(driverPage) == string.rep("5a", 16), "the page nonce is taken from the driver's bytes")

-- ─── Writes that match no row ───────────────────────────────────────

print("\n== Studio writes that match no row ==")

startStudio()

local function writeTo(method, body)
    sentQueries = {}
    local response = request("/api/tables/users/rows", method, AUTH, json.encode(body))
    return response, (response.body and json.decode(response.body)) or {}
end

-- The bundled driver counts the rows found, not the rows changed: 0 means no such row,
-- so the 1.x existence probe is gone.
affectedRowsResult = 0
local missingUpdate, missingUpdateBody = writeTo("PUT", { pk = "id", pkValue = 99, data = { name = "x" } })
check(missingUpdate.status == 404, "an update that matches no row answers 404")
check(missingUpdateBody.error and missingUpdateBody.error.code == "NOT_FOUND", "the missing-row update uses the NOT_FOUND error format")
check(#sentQueries == 1, "an update that matches no row sends no existence probe")

local missingDelete, missingDeleteBody = writeTo("DELETE", { pk = "id", pkValue = 99 })
check(missingDelete.status == 404, "a delete that matches no row answers 404")
check(missingDeleteBody.error and missingDeleteBody.error.code == "NOT_FOUND", "the missing-row delete uses the NOT_FOUND error format")
check(#sentQueries == 1, "a delete that matches no row sends no extra query")

affectedRowsResult = 1
local foundDelete = writeTo("DELETE", { pk = "id", pkValue = 3 })
check(foundDelete.status == 200, "a delete that removes a row still succeeds")
local foundUpdate = writeTo("PUT", { pk = "id", pkValue = 3, data = { name = "new" } })
check(foundUpdate.status == 200 and #sentQueries == 1, "an update that changes a row sends no existence probe")

local pageHtml = readFile("studio.html")

-- ─── Editor sends only what changed ─────────────────────────────────
-- The page logic runs in a browser; these checks pin the wiring in place.

print("\n== Studio editor payload ==")

local function functionBody(source, name)
    return source:match("\nfunction " .. name .. "%(.-\n}") or source:match("\nasync function " .. name .. "%(.-\n}") or ""
end

local submitEdit = functionBody(pageHtml, "submitEditCurrent")
check(submitEdit:find("changedFormData(collectFormData(), editingSnapshot)", 1, true) ~= nil,
    "the editor sends only the columns that differ from the row it opened")
check(submitEdit:find("No changes to save", 1, true) ~= nil, "an edit that changes nothing sends no request")
check(functionBody(pageHtml, "openEditModal"):find("editingSnapshot = collectFormData()", 1, true) ~= nil,
    "the editor snapshots the form as the row filled it")
check(functionBody(pageHtml, "buildInput"):find("inputTypeFor(column, value)", 1, true) ~= nil,
    "a tinyint(1) holding something other than 0, 1 or NULL is edited as a number")
check(functionBody(pageHtml, "isRowGone"):find("'NOT_FOUND'", 1, true) ~= nil,
    "the page recognises a write on a row that no longer exists")
check(submitEdit:find("if (!isRowGone(e)) return;\n        closeModal();\n        loadRows();", 1, true) ~= nil,
    "an update on a vanished row closes the editor and reloads the rows")
local deleteBody = functionBody(pageHtml, "executeDelete")
check(deleteBody:find("if (isRowGone(e)) loadRows();", 1, true) ~= nil,
    "a delete on a vanished row reloads the rows")
local _, deleteCloseCount = deleteBody:gsub("closeModal%(%)", "")
check(deleteCloseCount == 1,
    "a late NOT_FOUND on a delete does not close a modal opened since")

-- A response that arrives after another table (or page) was opened must not replace the
-- view: an edit would send the old rows' keys to the new table.
local selectBody = functionBody(pageHtml, "selectTable")
local loadRowsBody = functionBody(pageHtml, "loadRows")
check(pageHtml:find("\nlet viewSeq = 0;", 1, true) ~= nil and selectBody:find("const seq = ++viewSeq;", 1, true) ~= nil
    and loadRowsBody:find("const seq = ++viewSeq;", 1, true) ~= nil, "opening a table or loading rows starts a new view")
check(selectBody:find("/schema');\n        if (seq !== viewSeq) return;", 1, true) ~= nil,
    "a schema that arrives after another table was opened is ignored")
check(loadRowsBody:find("/rows?' + p.toString());\n        if (seq !== viewSeq", 1, true) ~= nil,
    "rows that arrive after the view changed are ignored")
check(loadRowsBody:find("} catch (error) {\n        if (seq !== viewSeq", 1, true) ~= nil,
    "a late failure does not replace the grid of the current view")
-- A table whose schema cannot be read (a listed `a-b` the server refuses) leaves the
-- table on screen open: its grid, key and name stay together.
local schemaAt = selectBody:find("/schema')", 1, true)
local tableAssignedAt = selectBody:find("currentTable = name; currentPage = 1; currentSort = null;", 1, true)
check(schemaAt ~= nil and tableAssignedAt ~= nil and tableAssignedAt > schemaAt and not selectBody:find("currentTable = null", 1, true),
    "a table that fails to open leaves the previous one selected")

-- Each /count is an introspection plus a COUNT(*): the sidebar reads each table once,
-- then only the opened table and the table just written to.
local renderTablesBody = functionBody(pageHtml, "renderTables")
check(not renderTablesBody:find("api(", 1, true) and renderTablesBody:find("if (!tableCounts.has(t)) requestCount(t);", 1, true) ~= nil,
    "re-rendering or filtering the table list only counts the tables never counted")
check(selectBody:find("requestCount(name);", 1, true) ~= nil, "opening a table refreshes its own count only")
local submitAddBody = functionBody(pageHtml, "submitAdd")
check(submitAddBody:find("requestCount(currentTable);", 1, true) ~= nil
    and deleteBody:find("requestCount(currentTable);", 1, true) ~= nil,
    "an insert or a delete refreshes the count of the current table")

-- A double click must not send the insert (or the update) twice.
check(submitAddBody:find("button.disabled = true;\n    try {", 1, true) ~= nil
    and submitAddBody:find("} finally {\n        releaseButton(button);", 1, true) ~= nil,
    "the insert button is disabled until the server answers")
check(submitEdit:find("button.disabled = true;\n    try {", 1, true) ~= nil
    and submitEdit:find("} finally {\n        releaseButton(button);", 1, true) ~= nil,
    "the save button is disabled until the server answers")
check(functionBody(pageHtml, "releaseButton"):find("if (!document.contains(button)) return;\n    button.disabled = false;", 1, true) ~= nil,
    "a submit button comes back usable when its modal stays open")
check(pageHtml:find("'submit-add': el => submitAdd(el),", 1, true) ~= nil
    and pageHtml:find("'submit-edit': el => submitEditCurrent(el),", 1, true) ~= nil,
    "the clicked button is handed to the submit handlers")

-- Deleting the only row of the last page shows the new last page, without looping when
-- the SELECT and the COUNT disagree.
local renderGridBody = functionBody(pageHtml, "renderGrid")
check(renderGridBody:find("const lastPage = Math.max(1, Math.ceil(total / currentPerPage));", 1, true) ~= nil
    and renderGridBody:find("if (total > 0 && lastPage < currentPage) { currentPage = lastPage; loadRows(); return; }", 1, true) ~= nil,
    "an empty page past the last one reloads the last page")

-- A generated column is read-only: its disabled field (a checkbox sends 0, a select its
-- first option) must not reach the insert, which the server refuses.
check(functionBody(pageHtml, "collectFormData"):find("if (column && isReadOnly(column)) return;", 1, true) ~= nil,
    "read-only fields are left out of the form data")

-- PostgreSQL reports a boolean DEFAULT TRUE as the expression 'true'.
check(functionBody(pageHtml, "fieldValue"):find("if (!row && column.type === 'boolean' && BOOLEAN_DEFAULTS.has(column.default))", 1, true) ~= nil,
    "a boolean default of 'true' or 'false' ticks the new row's checkbox accordingly")

-- The catalogue's generic texts promise highlighted fields and a sign-in form: the page has neither.
check(pageHtml:find("REASON_MESSAGES[error.reason] || CODE_MESSAGES[error.code] || error.message", 1, true) ~= nil
    and pageHtml:find("\n    VALIDATION_ERROR: '", 1, true) ~= nil and pageHtml:find("\n    AUTHENTICATION_REQUIRED: '", 1, true) ~= nil
    and pageHtml:find("run orvexstudio again", 1, true) ~= nil,
    "invalid requests and an expired session get messages that match this page")

-- Rows loaded while the Schema tab is shown (Add row from Schema, or a slow load) stay off the schema view.
check(loadRowsBody:find("if (isSchemaTabShown()) return;\n    const seq = ++viewSeq;", 1, true) ~= nil
    and loadRowsBody:find("if (seq !== viewSeq || isSchemaTabShown()) return;\n        renderGrid(", 1, true) ~= nil,
    "rows are not drawn under the Schema tab")

-- The filter badge and its Clear button follow the filter even when nothing matches.
local badgeAt = renderGridBody:find("fa.classList.toggle('show', !!fc.value);", 1, true)
local emptyAt = renderGridBody:find("if (!rows.length) {", 1, true)
check(badgeAt ~= nil and emptyAt ~= nil and badgeAt < emptyAt, "the filter badge is updated before the empty-result branch")

-- A text selection dragged from a field onto the backdrop must not close the editor.
check(pageHtml:find("document.addEventListener('mousedown', e => { overlayPressed = isOverlay(e.target); });", 1, true) ~= nil
    and pageHtml:find("if (isOverlay(e.target)) { if (overlayPressed) closeModal(); return; }", 1, true) ~= nil,
    "the backdrop closes the modal only when the press started on it")

-- Re-rendering removes the focused row, sort or page button: the focus stays in the main area.
check(pageHtml:find('<h2 class="page-title" tabindex="-1"></h2>', 1, true) ~= nil
    and loadRowsBody:find("renderGrid(d.rows || [], d.total || 0);\n        if (hadGridFocus) keepFocusInMain();", 1, true) ~= nil,
    "the focus lost by a grid reload moves to the table title")

-- Each NULL checkbox names its column for screen readers.
check(functionBody(pageHtml, "nullToggle"):find("'aria-label': 'NULL: ' + String(column.name)", 1, true) ~= nil,
    "the NULL checkbox is labelled with its column")

-- The table list says why it is empty, as a list item.
check(functionBody(pageHtml, "loadTables"):find("tablesFailed = true;", 1, true) ~= nil
    and pageHtml:find("'Tables could not be loaded.'", 1, true) ~= nil
    and renderTablesBody:find("h('div', { className: 'sidebar-empty', role: 'listitem' }, emptyTablesMessage())", 1, true) ~= nil,
    "the table list tells a load failure, an empty database and no match apart")

-- ─── Lockout from cross-site requests ───────────────────────────────

print("\n== Studio lockout from cross-site requests ==")

startStudio()
local crossSite
for _ = 1, 6 do crossSite = request("/?token=" .. string.rep("b", 64), "GET", {}, nil, "127.0.0.1:2") end
check(crossSite.status == 403, "a wrong query-string token on the page route still answers 403")
check(request("/api/connection", "GET", {}, nil, "127.0.0.1:2").status == 403,
    "wrong query-string tokens do not lock the address out")
for _ = 1, 5 do request("/?token=x", "GET", BAD_TOKEN, nil, "127.0.0.1:3") end
check(request("/api/connection", "GET", {}, nil, "127.0.0.1:3").status == 429,
    "wrong X-Studio-Token headers still lock the address out")

print("\n== Studio query-string token throttling ==")

local queryClock = os.time
local queryNow = queryClock()
os.time = function(t) if t then return queryClock(t) end return queryNow end
startStudio()
local wrongQuery = "/?token=" .. string.rep("c", 64)
local queryAttempt
for _ = 1, 20 do queryAttempt = request(wrongQuery, "GET", {}, nil, "127.0.0.1:4") end
check(queryAttempt.status == 403, "the first 20 wrong query-string tokens answer 403")
for _ = 1, 5 do queryAttempt = request(wrongQuery, "GET", {}, nil, "127.0.0.1:4") end
check(queryAttempt.status == 429, "query-string token attempts are throttled after 20 failures")
queryNow = queryNow + 15
local throttled = request(wrongQuery, "GET", {}, nil, "127.0.0.1:4")
check(throttled.headers["Retry-After"] == "45", "a throttled query-string token says when the window reopens (got "
    .. tostring(throttled.headers["Retry-After"]) .. ")")
queryNow = queryNow - 15
check(request("/?token=" .. configuredToken, "GET", {}, nil, "127.0.0.1:4").status == 429,
    "a throttled address cannot tell a valid query-string token from a wrong one")
check(request("/api/connection", "GET", AUTH, nil, "127.0.0.1:4").status == 200,
    "query-string throttling leaves the header token alone")
local throttleLogs = countLogs(function(event) return event.technicalMessage == "Studio query-string token attempts throttled" end)
check(throttleLogs == 1, "query-string throttling is logged once per window (got " .. throttleLogs .. ")")
queryNow = queryNow + 60
check(request("/?token=" .. configuredToken, "GET", {}, nil, "127.0.0.1:4").status == 200,
    "query-string tokens are accepted again once the window has passed")
os.time = queryClock

print("\n== Studio Host and Fetch Metadata checks ==")

startStudio()
local evilHost = { ["x-studio-token"] = configuredToken, Host = "evil.example:30120" }
check(request("/api/connection", "GET", evilHost).status == 404, "a foreign Host is refused with a silent 404")
check(request("/api/connection", "GET", { ["x-studio-token"] = configuredToken, Host = NO_HOST }).status == 404,
    "a request without Host is refused")
for _, host in ipairs({ "localhost:30120", "LOCALHOST", "127.0.0.1:30120", "[::1]:30120", "192.168.1.5:30120" }) do
    check(request("/api/connection", "GET", { ["x-studio-token"] = configuredToken, Host = host }).status == 200,
        "Host " .. host .. " is accepted")
end
clearLogs()
for _ = 1, 10 do request("/api/connection", "GET", { ["x-studio-token"] = "x", Host = "rebind.example" }, nil, "127.0.0.1:5") end
check(#loggedEvents == 0, "foreign-Host requests are not logged")
check(request("/api/connection", "GET", {}, nil, "127.0.0.1:5").status == 403,
    "a rebound page cannot lock the operator out")
for _ = 1, 130 do
    request("/api/connection", "GET", { ["x-studio-token"] = "x", ["Sec-Fetch-Site"] = "cross-site" }, nil, "127.0.0.1:6")
end
check(request("/api/connection", "GET", {}, nil, "127.0.0.1:6").status == 403,
    "cross-site requests neither fill the rate limit nor the lockout")
check(request("/?token=" .. configuredToken, "GET", { ["Sec-Fetch-Site"] = "cross-site" }).status == 404,
    "a cross-site page load is refused even with the token")
check(request("/?token=" .. configuredToken, "GET", { ["Sec-Fetch-Site"] = "none" }).status == 200,
    "a typed-in URL (Sec-Fetch-Site: none) loads the page")
check(request("/api/connection", "GET", { ["x-studio-token"] = configuredToken, ["Sec-Fetch-Site"] = "same-origin" }).status == 200,
    "same-origin API calls are accepted")

startStudio({ orvex_studio_host = "studio.example.lan, other.lan" })
check(request("/api/connection", "GET", { ["x-studio-token"] = configuredToken, Host = "Studio.Example.LAN:30120" }).status == 200,
    "a host listed in orvex_studio_host is accepted")
check(request("/api/connection", "GET", { ["x-studio-token"] = configuredToken, Host = "evil.example" }).status == 404,
    "orvex_studio_host does not open other names")

print("\n== Studio response hardening and methods ==")

startStudio()
local apiHeaders = request("/api/connection", "GET", AUTH).headers
check(apiHeaders["Content-Security-Policy"] == "default-src 'none'; frame-ancestors 'none'", "JSON responses carry a deny-all CSP")
check(apiHeaders["Cross-Origin-Resource-Policy"] == "same-origin", "JSON responses set CORP same-origin")
check(apiHeaders["Cross-Origin-Opener-Policy"] == "same-origin", "JSON responses set COOP same-origin")
local notFoundHeaders = request("/api/connection", "GET", AUTH, nil, "198.51.100.7:1").headers
check(notFoundHeaders["Content-Security-Policy"] == "default-src 'none'; frame-ancestors 'none'", "silent 404 carries a deny-all CSP")
check(notFoundHeaders["Cross-Origin-Resource-Policy"] == "same-origin", "silent 404 sets CORP same-origin")
local pageHeaders = request("/", "GET", AUTH).headers
check(pageHeaders["Cross-Origin-Opener-Policy"] == "same-origin", "the page sets COOP same-origin")
check(pageHeaders["Content-Security-Policy"]:find("'nonce-", 1, true) ~= nil, "the page keeps its nonce CSP")
check(request("/", "HEAD", AUTH).status == 200, "HEAD serves the page")
local postPage = request("/", "POST", AUTH)
check(postPage.status == 405 and postPage.headers.Allow == "GET, HEAD", "the page answers 405 to POST with Allow: GET, HEAD")
check(request("/", "DELETE", AUTH).status == 405, "the page answers 405 to DELETE")
local patchRows = request("/api/tables/users/rows", "PATCH", AUTH)
check(patchRows.status == 405 and patchRows.headers.Allow == "DELETE, GET, POST, PUT",
    "a known API route answers 405 with Allow for an unsupported method")
local postConnection = request("/api/connection", "POST", AUTH, "{}")
check(postConnection.status == 405 and postConnection.headers.Allow == "GET" and not postConnection.bodyRead,
    "a 405 is answered before the body is read")
check(request("/api/nope", "GET", AUTH).status == 404, "an unknown API route still answers 404")

-- ─── Periodic configured tokens ─────────────────────────────────────

print("\n== Studio periodic configured tokens ==")

for label, periodicToken in pairs({
    ["a repeated digit run"] = string.rep("0123456789", 4),
    ["a repeated keyboard run with a partial tail"] = string.rep("qwertyuiop", 4) .. "qwer",
    ["two copies of a 16-character pattern"] = string.rep("a1b2c3d4e5f6g7h8", 2),
}) do
    activationOutput(periodicToken)
    check(request("/api/connection", "GET", { ["x-studio-token"] = periodicToken }).status == 404,
        "Studio refuses to start with " .. label)
end

-- ─── Restart after expiry ───────────────────────────────────────────

print("\n== Studio restart after expiry ==")

local clockTime = os.time
local frozenNow = clockTime()
os.time = function(t) if t then return clockTime(t) end return frozenNow end
startStudio()
frozenNow = frozenNow + 1800
local restartOutput = capturePrints(function() studioCommand(0, {}) end)
check(restartOutput:find("Already running", 1, true) == nil, "an expired session does not block orvexstudio")
check(restartOutput:find("?token=", 1, true) ~= nil, "orvexstudio starts a new session once the previous one expired")
check(request("/api/connection", "GET", AUTH).status == 200, "the restarted session answers")
local stillRunning = capturePrints(function() studioCommand(0, {}) end)
check(stillRunning:find("Already running", 1, true) ~= nil, "a live session still answers Already running")
os.time = clockTime

-- ─── JSON encoder ───────────────────────────────────────────────────

print("\n== Studio JSON encoder ==")

startStudio()

tableRows = {
    { id = 1, name = "a\1b\0c\8\12\31\127", note = 'quote " back \\ nl \n tab \t', utf8 = "é€" },
    { id = 2, ratio = 0 / 0, big = math.huge, small = -math.huge, float = 1.5 },
}
local encoded = request("/api/tables/users/rows", "GET", AUTH).body
check(encoded ~= nil and not encoded:find("[%z\1-\31\127]"), "encoded JSON contains no raw control character")
check(encoded:find('"a\\u0001b\\u0000c\\b\\f\\u001f\\u007f"', 1, true) ~= nil, "control characters are escaped as \\uXXXX or short escapes")
check(encoded:find('"quote \\" back \\\\ nl \\n tab \\t"', 1, true) ~= nil, "quotes, backslashes, newlines and tabs are escaped")
check(encoded:find('"é€"', 1, true) ~= nil, "UTF-8 text is preserved")
check(encoded:find('"ratio":null', 1, true) ~= nil, "NaN is encoded as null")
check(encoded:find('"big":null', 1, true) ~= nil and encoded:find('"small":null', 1, true) ~= nil, "infinities are encoded as null")
check(encoded:find('"float":1.5', 1, true) ~= nil, "finite numbers are preserved")
check(not encoded:find("nan", 1, true) and not encoded:find("inf", 1, true), "no bare nan/inf token is emitted")
local parsedOk, parsed = pcall(json.decode, encoded)
check(parsedOk, "the response parses with a strict JSON decoder")
check(parsedOk and parsed.rows[1].note == 'quote " back \\ nl \n tab \t', "escaped strings decode back to the original text")
check(parsedOk and parsed.rows[1].name == "a\1b\0c\8\12\31\127", "control characters decode back to the original bytes")

-- A DOUBLE keeps every digit: tostring stops at 14 significant digits.
local doubles = { 0.1 + 0.2, 2 ^ 53 + 0.0, 123456789.123456789, 1234.5678901234567 }
tableRows = { { id = 3, a = doubles[1], b = doubles[2], c = doubles[3], d = doubles[4], e = 0.5 } }
local precise = request("/api/tables/users/rows", "GET", AUTH).body
local preciseOk, preciseParsed = pcall(json.decode, precise)
local preciseRow = preciseOk and preciseParsed.rows[1] or {}
check(preciseRow.a == doubles[1] and preciseRow.b == doubles[2] and preciseRow.c == doubles[3] and preciseRow.d == doubles[4],
    "doubles survive the JSON round trip exactly")
check(precise:find('"e":0.5', 1, true) ~= nil and precise:find('"b":9007199254740992', 1, true) ~= nil,
    "a float keeps its shortest exact text")
tableRows = {}

-- ─── Dialect ────────────────────────────────────────────────────────

print("\n== Studio starts on PostgreSQL (J11) ==")

OrvexORM.dialect = function() return "postgres" end
activationOutput(configuredToken)
check(request("/api/connection", "GET", AUTH).status == 200, "Studio starts on a postgres:// connection")
OrvexORM.dialect = nil

studioCommand(0, { "stop" })
Logger.setSink(nil)

print(("\n== Results: %d passed, %d failed ==\n"):format(passed, failed))
os.exit(failed == 0 and 0 or 1)
