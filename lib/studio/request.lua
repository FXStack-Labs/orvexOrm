-- lib/studio/request.lua
-- Reading a Studio HTTP request: headers, path and query string, the
-- correlation id, the token carrier and the request body.

local Errors = OrvexErrors or require("utils.errors")

local MAX_BODY_BYTES = 1024 * 1024
local MAX_PATH_LENGTH = 2048

-- ─── Headers ───────────────────────────────────────────────────────

local function headerValue(headers, name)
    for key, value in pairs(headers) do
        if type(key) == "string" and key:lower() == name then return value end
    end
    return nil
end

local function correlationIdFrom(req)
    local headers = req.headers or {}
    local supplied = headers["x-correlation-id"] or headers["X-Correlation-Id"]
    if type(supplied) == "string" and supplied:match("^[%w%-_]+$") and #supplied <= 80 then return supplied end
    return Errors.generateId("REQ")
end

-- ─── Path and query string ─────────────────────────────────────────

local function parseQuery(queryString)
    local params = {}
    if not queryString then return params end
    for k, v in queryString:gmatch("([^&=]+)=([^&]*)") do
        v = v:gsub("%+", " ")
        params[k] = v:gsub("%%(%x%x)", function(h) return string.char(tonumber(h, 16)) end)
    end
    return params
end

---@return string|nil path nil when the request path exceeds MAX_PATH_LENGTH
---@return table params the decoded query string
local function parseRequestPath(rawPath)
    if #rawPath > MAX_PATH_LENGTH then return nil, {} end
    local path, queryString = rawPath:match("^([^?]*)%??(.*)$")
    return path, parseQuery(queryString)
end

local function isPageRoute(path) return path == "/" or path == "" end

local function isPageMethod(method) return method == "GET" or method == "HEAD" end

-- ─── Token carrier ─────────────────────────────────────────────────

-- The header is the only accepted carrier for API calls. The query-string
-- token is tolerated on the page route only, for the URL printed in the console.
---@return string|nil token
---@return boolean fromHeader true when the token came from X-Studio-Token
local function requestTokenFrom(req, path, params)
    local token = headerValue(req.headers or {}, "x-studio-token")
    if token then return token, true end
    if isPageRoute(path) then return params.token, false end
    return nil, false
end

-- Only a supplied header token fills the lockout. Any web page can make the
-- browser load `/?token=x`, but cannot set X-Studio-Token without a CORS
-- preflight, so a query-string token only feeds its own, looser throttle.
-- A token-less reload is not a guess and must not lock the operator out.
local function isSuppliedToken(token) return token ~= nil and token ~= "" end

-- ─── Body ──────────────────────────────────────────────────────────

local function hasRequestBody(method)
    return method == "POST" or method == "PUT" or method == "DELETE"
end

---@return integer|nil length the declared Content-Length, nil for a chunked body
local function declaredBodyLength(headers)
    local transferEncoding = headerValue(headers, "transfer-encoding")
    if type(transferEncoding) == "string" and transferEncoding:lower():find("chunked", 1, true) then return nil end
    return tonumber(headerValue(headers, "content-length")) or 0
end

-- FXServer has no req.body: it hands the complete body to the callback given
-- to req.setDataHandler, and only when the request has one (Content-Length
-- > 0 or chunked). Without a body that callback never runs, so answer at once.
-- A declared oversize is refused before buffering; a chunked one on delivery.
--- FXServer passes its functions as function references, callable tables (type "table").
---@param value any
---@return boolean
local function isCallable(value)
    if type(value) == "function" then return true end
    local meta = type(value) == "table" and getmetatable(value) or nil
    return type(meta) == "table" and meta.__call ~= nil
end

local function readRequestBody(req, onBody, onTooLarge)
    local declared = declaredBodyLength(req.headers or {})
    if (declared and declared <= 0) or not isCallable(req.setDataHandler) then return onBody("") end
    if declared and declared > MAX_BODY_BYTES then return onTooLarge() end
    req.setDataHandler(function(data)
        if type(data) ~= "string" or #data > MAX_BODY_BYTES then return onTooLarge() end
        onBody(data)
    end)
end

---@class OrvexStudioRequestModule
local StudioRequest = {
    headerValue       = headerValue,
    correlationIdFrom = correlationIdFrom,
    parseRequestPath  = parseRequestPath,
    isPageRoute       = isPageRoute,
    isPageMethod      = isPageMethod,
    requestTokenFrom  = requestTokenFrom,
    isSuppliedToken   = isSuppliedToken,
    hasRequestBody    = hasRequestBody,
    readRequestBody   = readRequestBody,
}

OrvexStudioRequest = StudioRequest
return StudioRequest
