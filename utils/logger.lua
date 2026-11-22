-- utils/logger.lua

---@class OrvexLogger
local Logger = { _enabled = false, _sink = nil }

local sensitiveKeys = {
    authorization = true, cookie = true, password = true, passwd = true,
    secret = true, token = true, accesstoken = true, refreshtoken = true,
    apikey = true, cardnumber = true, cvv = true, connectionstring = true,
}

local REDACTED = "[REDACTED]"
--- The raw server text of an OrvexDbError: it may hold the values of a row (duplicate
--- key, check constraint...), so no log line ever carries it (plan 2.0, J12).
local DROPPED_KEYS = { dbmessage = true }
local EXCERPT_LENGTH = 80

--- "pwd" → "[Pp][Ww][Dd]": a Lua pattern that matches the word in any case.
---@param word string
---@return string
local function caseless(word)
    return (word:gsub("%a", function(char) return "[" .. char:upper() .. char:lower() .. "]" end))
end

-- Password keys of connection strings and logs, whatever their case (the driver reads
-- keys without regard to case). pwd and pass only as whole words.
local PASSWORD_KEYS = {
    caseless("password") .. "%s*[=:]%s*",
    "%f[%w]" .. caseless("pwd") .. "%s*=%s*",
    "%f[%w]" .. caseless("pass") .. "%s*=%s*",
}

-- Credential literals written into raw SQL or DDL, which are not params: MySQL and
-- MariaDB IDENTIFIED [WITH <plugin>] BY '...', PASSWORD('...'), PASSWORD '...' (MariaDB
-- BY PASSWORD, PostgreSQL CREATE/ALTER ROLE|USER). Each pattern ends on the opening quote.
local QUOTE = "['\"]"
local CREDENTIAL_LITERALS = {
    "%f[%w]" .. caseless("identified") .. "%s+" .. caseless("by") .. "%s*" .. QUOTE,
    "%f[%w]" .. caseless("identified") .. "%s+" .. caseless("with") .. "%s+[`'\"]?[%w_]+[`'\"]?%s+"
        .. caseless("by") .. "%s*" .. QUOTE,
    "%f[%w]" .. caseless("password") .. "%s*%(%s*" .. QUOTE,
    "%f[%w]" .. caseless("password") .. "%s+" .. QUOTE,
}

--- Index of the last character of the value starting at `start`: through the closing
--- quote of a quoted value, else up to the next ';', '&' or line break.
---@param text string
---@param start integer
---@return integer
local function valueEnd(text, start)
    local quote = text:sub(start, start)
    if quote == '"' or quote == "'" then
        local close = text:find(quote, start + 1, true)
        return close or #text
    end
    local stop = text:find("[;&\r\n]", start)
    return stop and stop - 1 or #text
end

--- Replaces the value after each match of `keyPattern`. A pattern that ends on the
--- opening quote of a literal (`quoted`) masks the quotes too.
---@param text string
---@param keyPattern string
---@param quoted? boolean
---@return string
local function maskValues(text, keyPattern, quoted)
    local parts, from = {}, 1
    while true do
        local _, keyEnd = text:find(keyPattern, from)
        if not keyEnd then break end
        local valueStart = quoted and keyEnd or keyEnd + 1
        parts[#parts + 1] = text:sub(from, valueStart - 1) .. REDACTED
        from = valueEnd(text, valueStart) + 1
    end
    parts[#parts + 1] = text:sub(from)
    return table.concat(parts)
end

---@param value string
---@return string
local function sanitizeString(value)
    local clean = value:gsub("([?&][Tt][Oo][Kk][Ee][Nn]=)[^&%s]+", "%1" .. REDACTED)
    clean = clean:gsub("([Bb]earer%s+)[%w%._%-]+", "%1" .. REDACTED)
    -- Any scheme://user:password@ (mysql, mariadb, postgres...), the user possibly empty.
    -- The greedy match runs to the last '@' of the line, so a password holding '@' or
    -- spaces is masked whole.
    clean = clean:gsub("(%a[%w+.-]*://[^:%s/@]*:)[^\r\n]*(@)", "%1" .. REDACTED .. "%2")
    for _, keyPattern in ipairs(PASSWORD_KEYS) do clean = maskValues(clean, keyPattern) end
    for _, literalPattern in ipairs(CREDENTIAL_LITERALS) do clean = maskValues(clean, literalPattern, true) end
    return clean
end

local function sanitize(value, key, seen)
    local normalized = key and tostring(key):lower():gsub("[^%w]", "")
    if normalized and DROPPED_KEYS[normalized] then return nil end
    if normalized and sensitiveKeys[normalized] then return REDACTED end
    if type(value) == "string" then return sanitizeString(value) end
    if type(value) ~= "table" then return value end
    seen = seen or {}
    if seen[value] then return "[CIRCULAR]" end
    seen[value] = true
    local clean = {}
    for childKey, childValue in pairs(value) do clean[childKey] = sanitize(childValue, childKey, seen) end
    seen[value] = nil
    return clean
end

local SHORT_ESCAPES = { ['"'] = '\\"', ["\\"] = "\\\\", ["\n"] = "\\n", ["\r"] = "\\r", ["\t"] = "\\t" }

---@param char string
---@return string
local function escapeChar(char)
    return SHORT_ESCAPES[char] or ("\\u%04x"):format(char:byte())
end

--- JSON string escaping that is also safe to print on the FiveM console:
--- every control character (ESC included) becomes \u00XX, and the caret of a
--- ^0-^9 colour code becomes ^, so logged data cannot recolour or rewrite
--- the console. Both are valid JSON escapes: decoding gives the original text.
---@param value string
---@return string
local function escapeString(value)
    local escaped = value:gsub('[%c"\\]', escapeChar):gsub("%^(%d)", "\\u005e%1")
    return escaped
end

local function encode(value)
    if value == nil then return "null" end
    if type(value) == "boolean" or type(value) == "number" then return tostring(value) end
    if type(value) == "string" then return '"' .. escapeString(value) .. '"' end
    if type(value) ~= "table" then return encode(tostring(value)) end
    local parts = {}
    for key, child in pairs(value) do parts[#parts + 1] = encode(tostring(key)) .. ":" .. encode(child) end
    table.sort(parts)
    return "{" .. table.concat(parts, ",") .. "}"
end

local function emit(level, message, context)
    local event = sanitize(context or {})
    event.timestamp = os.date("!%Y-%m-%dT%H:%M:%SZ")
    event.level = level
    event.message = sanitize(tostring(message))
    event.service = event.service or "orvexorm"
    local line = encode(event)
    local delivered = Logger._sink and pcall(Logger._sink, line, event)
    if not delivered then print(line) end
end

function Logger.setEnabled(enabled) Logger._enabled = enabled end
function Logger.setSink(sink) Logger._sink = sink end
function Logger.sanitize(value) return sanitize(value) end

function Logger.query(sql, params)
    if Logger._enabled then emit("debug", "Database query", { sql = sql, parameterCount = params and #params or 0 }) end
end

--- First 80 characters of `sql`, whitespace runs collapsed, credential literals masked
--- before the cut, "..." when cut. Cut on a UTF-8 character boundary (on a byte when
--- `sql` is not valid UTF-8).
---@param sql string
---@return string
function Logger.excerpt(sql)
    local flat = sanitizeString(tostring(sql):gsub("%s+", " "):match("^%s*(.-)%s*$"))
    local length = utf8.len(flat)
    if length == nil then
        if #flat <= EXCERPT_LENGTH then return flat end
        return flat:sub(1, EXCERPT_LENGTH) .. "..."
    end
    if length <= EXCERPT_LENGTH then return flat end
    return flat:sub(1, utf8.offset(flat, EXCERPT_LENGTH + 1) - 1) .. "..."
end

--- Warns about a statement that took `durationMs` (orvex_slow_query_ms): an excerpt of
--- the SQL and the timing, never a param.
---@param sql string
---@param durationMs number
---@param thresholdMs integer
---@param extra? { failed?: boolean, queries?: integer }
function Logger.slowQuery(sql, durationMs, thresholdMs, extra)
    emit("warn", "[OrvexORM] slow query", {
        sql = Logger.excerpt(sql),
        durationMs = durationMs,
        thresholdMs = thresholdMs,
        failed = extra and extra.failed or nil,
        queries = extra and extra.queries or nil,
    })
end

function Logger.info(message, context)
    if Logger._enabled then emit("info", message, context) end
end

function Logger.warn(message, context) emit("warn", message, context) end
function Logger.error(message, context) emit("error", message, context) end

OrvexLogger = Logger
return Logger
