-- utils/logger.lua

-- luacheck: read globals GetConvar GetCurrentResourceName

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
--- Longest string a log line carries, in bytes, cut after masking: logged errors may hold
--- caller data (a where value), and the line must stay cheap to build and print.
local MAX_LOGGED_STRING = 2048
--- Characters after the first letter of a URL scheme (RFC 3986).
local SCHEME_CHAR = "[%w+.-]"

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
    -- JSON or Lua-table form, "password": "..." : the quote after the colon is required,
    -- so a quoted column of generated SQL ("password" = ?, "password"::text) is kept.
    caseless("password") .. "[\"']%s*:%s*%f[\"']",
    "%f[%w]" .. caseless("pwd") .. "%s*=%s*",
    "%f[%w]" .. caseless("pass") .. "%s*=%s*",
}

-- Credential literals written into raw SQL or DDL, which are not params: MySQL and
-- MariaDB IDENTIFIED [WITH <plugin>] BY '...', PASSWORD('...'), PASSWORD '...' (MariaDB
-- BY PASSWORD, PostgreSQL CREATE/ALTER ROLE|USER, E'...' included), REPLACE '...' (the
-- current password). Each pattern ends on the opening quote. SET PASSWORD FOR: see below.
local QUOTE = "['\"]"
local CREDENTIAL_LITERALS = {
    "%f[%w]" .. caseless("identified") .. "%s+" .. caseless("by") .. "%s*" .. QUOTE,
    "%f[%w]" .. caseless("identified") .. "%s+" .. caseless("with") .. "%s+[`'\"]?[%w_]+[`'\"]?%s+"
        .. caseless("by") .. "%s*" .. QUOTE,
    "%f[%w]" .. caseless("password") .. "%s*%(%s*" .. QUOTE,
    "%f[%w]" .. caseless("password") .. "%s+[eE]?" .. QUOTE,
    "%f[%w]" .. caseless("replace") .. "%s+" .. QUOTE,
}
local SET_PASSWORD_FOR = "%f[%w]" .. caseless("set") .. "%s+" .. caseless("password") .. "%s+" .. caseless("for") .. "%s"

--- Index of the last character of the value starting at `start`: through the closing
--- quote of a quoted value (past doubled quotes and backslash escapes), else up to the
--- next ';', '&' or line break.
---@param text string
---@param start integer
---@return integer
local function valueEnd(text, start)
    local quote = text:sub(start, start)
    if quote == '"' or quote == "'" then
        local special, from = "[\\" .. quote .. "]", start + 1
        while true do
            local at = text:find(special, from)
            if not at then return #text end
            if text:sub(at, at) == quote and text:sub(at + 1, at + 1) ~= quote then return at end
            from = at + 2
        end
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

--- Masks the literal of SET PASSWORD FOR <account> = '...'. The account may hold spaces, so
--- the first '=' after FOR ends it: each '=' is looked for once, linear.
---@param text string
---@return string
local function maskSetPasswordFor(text)
    local parts, from, cursor = {}, 1, 1
    while true do
        local _, accountStart = text:find(SET_PASSWORD_FOR, cursor)
        if not accountStart then break end
        local equal = text:find("=", accountStart, true)
        if not equal then break end
        local quote = text:match("^%s*()['\"]", equal + 1)
        cursor = equal + 1
        if quote then
            parts[#parts + 1] = text:sub(from, quote - 1) .. REDACTED
            from = valueEnd(text, quote) + 1
            cursor = from
        end
    end
    parts[#parts + 1] = text:sub(from)
    return table.concat(parts)
end

--- Start of the scheme that ends just before `separator` ("://"), not before `floor`:
--- the first letter of the scheme characters run, nil when the run has no letter.
---@param text string
---@param separator integer
---@param floor integer
---@return integer?
local function schemeStart(text, separator, floor)
    local start = separator
    while start > floor and text:sub(start - 1, start - 1):match(SCHEME_CHAR) do start = start - 1 end
    -- Searched inside the run only: a search to the end of `text` would make every
    -- letter-free scheme ("1://1://...") rescan the rest, quadratic in the length.
    local letter = text:sub(start, separator - 1):find("%a")
    return letter and start + letter - 1 or nil
end

--- Masks the password of every scheme://user:password@ (mysql, mariadb, postgres...), the
--- user possibly empty. The mask runs to the last '@' of the line, so a password holding
--- '@' or spaces is masked whole. Linear in the length of `text`: plain searches only, no
--- backtracking pattern (a long run of letters must not stall the server thread).
---@param text string
---@return string
local function maskUrlPasswords(text)
    local parts, from, cursor = {}, 1, 1
    while true do
        local separator = text:find("://", cursor, true)
        if not separator then break end
        local start = schemeStart(text, separator, from)
        local userEnd = select(2, text:find("^[^:%s/@]*", separator + 3))
        local colon = userEnd + 1
        if start == nil or text:sub(colon, colon) ~= ":" then
            cursor = separator + 3
        else
            local at = select(2, text:find("^[^\r\n]*@", colon + 1))
            if at == nil then
                -- No '@' left on this line: no later scheme of the line can match either.
                local lineBreak = text:find("[\r\n]", colon + 1)
                if not lineBreak then break end
                cursor = lineBreak + 1
            else
                parts[#parts + 1] = text:sub(from, colon) .. REDACTED .. "@"
                from, cursor = at + 1, at + 1
            end
        end
    end
    parts[#parts + 1] = text:sub(from)
    return table.concat(parts)
end

--- `text` cut to MAX_LOGGED_STRING bytes on a UTF-8 boundary (on a byte when not UTF-8).
---@param text string
---@return string
local function bounded(text)
    if #text <= MAX_LOGGED_STRING then return text end
    local cut = MAX_LOGGED_STRING
    while cut > 1 and (text:byte(cut + 1) & 0xC0) == 0x80 do cut = cut - 1 end
    return text:sub(1, cut) .. "..."
end

-- Query params whose name ends in token (token, access_token, Refresh_Token...), any case.
local QUERY_TOKEN = "([?&][%w_]*" .. caseless("token") .. "=)[^&%s]+"
-- Bearer credentials in any case (HTTP auth schemes are caseless), the whole RFC 6750
-- b64token: letters, digits, - . _ ~ + / and the = padding.
local BEARER_TOKEN = "(" .. caseless("bearer") .. "%s+)[%w%-%._~%+/]+=*"

---@param value string
---@return string
local function sanitizeString(value)
    local clean = value:gsub(QUERY_TOKEN, "%1" .. REDACTED)
    clean = clean:gsub(BEARER_TOKEN, "%1" .. REDACTED)
    clean = maskUrlPasswords(clean)
    for _, keyPattern in ipairs(PASSWORD_KEYS) do clean = maskValues(clean, keyPattern) end
    for _, literalPattern in ipairs(CREDENTIAL_LITERALS) do clean = maskValues(clean, literalPattern, true) end
    clean = maskSetPasswordFor(clean)
    return clean
end

local function sanitize(value, key, seen)
    local normalized = key and tostring(key):lower():gsub("[^%w]", "")
    if normalized and DROPPED_KEYS[normalized] then return nil end
    if normalized and sensitiveKeys[normalized] then return REDACTED end
    if type(value) == "string" then return bounded(sanitizeString(value)) end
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

-- ─── Debug mode ───────────────────────────────────────────────────

--- Server-wide debug switch: "true" (or "1") turns debug on in every resource, "false"
--- (or "0") turns it off, a comma-separated list of resource names turns it on in those
--- resources only. Set, it wins over ORM.debug(); empty, ORM.debug() decides.
local DEBUG_CONVAR = "orvex_debug"
local CONVAR_ON = { ["true"] = true, ["1"] = true }
local CONVAR_OFF = { ["false"] = true, ["0"] = true }

--- Debug state the convar imposes on this resource (nil: the code decides), and the
--- os.time() second of the read: the convar is read at most once per second, so a logged
--- statement does not pay a native call (a change applies within a second).
local debugConvarCache = { state = nil, readAt = nil }

--- Whether `list` (names separated by commas, spaces around them ignored) holds `name`.
---@param list string
---@param name string
---@return boolean
local function listHolds(list, name)
    for entry in list:gmatch("[^,]+") do
        if entry:match("^%s*(.-)%s*$") == name then return true end
    end
    return false
end

--- The state orvex_debug imposes on the resource running this copy of the ORM.
---@return boolean|nil
local function readDebugConvar()
    if type(GetConvar) ~= "function" then return nil end
    local value = tostring(GetConvar(DEBUG_CONVAR, "")):match("^%s*(.-)%s*$")
    if value == "" then return nil end
    local lowered = value:lower()
    if CONVAR_ON[lowered] then return true end
    if CONVAR_OFF[lowered] then return false end
    local resource = type(GetCurrentResourceName) == "function" and GetCurrentResourceName() or nil
    return resource ~= nil and listHolds(value, resource)
end

---@return boolean|nil
local function debugConvarState()
    local second = os.time()
    if debugConvarCache.readAt ~= second then
        debugConvarCache = { state = readDebugConvar(), readAt = second }
    end
    return debugConvarCache.state
end

--- Debug mode chosen by the code (ORM.debug), following the Lua truth of `enabled`. The
--- convar orvex_debug, when set, wins over it.
function Logger.setEnabled(enabled) Logger._enabled = enabled and true or false end
--- Whether debug mode is on (statements are logged): orvex_debug when set, else the
--- choice of the code.
---@return boolean
function Logger.isEnabled()
    local imposed = debugConvarState()
    if imposed ~= nil then return imposed end
    return Logger._enabled == true
end
--- Sends the log lines of this resource's copy of the ORM to `sink(line, fields)` instead of
--- the console: `line` is the JSON line, `fields` the table it encodes (same fields, already
--- masked, dbMessage dropped). A sink that raises loses nothing: the line is printed. nil
--- restores the console.
---@param sink fun(line: string, fields: table)|nil
function Logger.setSink(sink) Logger._sink = sink end
function Logger.sanitize(value) return sanitize(value) end

--- Debug mode only: the SQL and the number of params, never their values.
function Logger.query(sql, params)
    if Logger.isEnabled() then emit("debug", "Database query", { sql = sql, parameterCount = params and #params or 0 }) end
end

--- First `maxChars` characters of `sql` (80 by default), whitespace runs collapsed,
--- credential literals masked before the cut, "..." when cut. Cut on a UTF-8 character
--- boundary (on a byte when `sql` is not valid UTF-8).
---@param sql string
---@param maxChars? integer
---@return string
function Logger.excerpt(sql, maxChars)
    local limit = maxChars or EXCERPT_LENGTH
    local flat = sanitizeString(tostring(sql):gsub("%s+", " "):match("^%s*(.-)%s*$"))
    local length = utf8.len(flat)
    if length == nil then
        if #flat <= limit then return flat end
        return flat:sub(1, limit) .. "..."
    end
    if length <= limit then return flat end
    return flat:sub(1, utf8.offset(flat, limit + 1) - 1) .. "..."
end

--- Warns about a statement that took `durationMs` (orvex_slow_query_ms): an excerpt of
--- the SQL, the calling resource and the timing, never a param. dbMs, poolWaitMs and
--- bridgeMs split durationMs when the driver tells (database/adapter.lua).
---@param sql string
---@param durationMs number wall time
---@param thresholdMs integer
---@param extra? { failed?: boolean, queries?: integer, resource?: string, dbMs?: number, poolWaitMs?: number, bridgeMs?: number }
function Logger.slowQuery(sql, durationMs, thresholdMs, extra)
    extra = extra or {}
    emit("warn", "[OrvexORM] slow query", {
        sql = Logger.excerpt(sql),
        durationMs = durationMs,
        thresholdMs = thresholdMs,
        failed = extra.failed or nil,
        queries = extra.queries,
        resource = extra.resource,
        dbMs = extra.dbMs,
        poolWaitMs = extra.poolWaitMs,
        bridgeMs = extra.bridgeMs,
    })
end

function Logger.info(message, context)
    if Logger.isEnabled() then emit("info", message, context) end
end

function Logger.warn(message, context) emit("warn", message, context) end
function Logger.error(message, context) emit("error", message, context) end

OrvexLogger = Logger
return Logger
