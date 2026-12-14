-- utils/helpers.lua

local SqlLexer = OrvexSqlLexer or require("utils.sql_lexer")
local MYSQL_RULES = SqlLexer.RULES.mysql

local table_sort = table.sort
local type = type
local tostring = tostring
local string_match = string.match
local string_upper = string.upper

---@class OrvexHelpers
local Helpers = {}

---@param t table
---@return table
function Helpers.shallowCopy(t)
    local out = {}
    for k, v in pairs(t) do
        out[k] = v
    end
    return out
end

---@param value any
---@param copies table<table, table> tables already copied, so cycles stay cycles
---@return any
local function deepCopyValue(value, copies)
    if type(value) ~= "table" then return value end
    if copies[value] then return copies[value] end
    local out = {}
    copies[value] = out
    for k, v in pairs(value) do
        out[deepCopyValue(k, copies)] = deepCopyValue(v, copies)
    end
    return out
end

--- Copy of `t` and of every table it reaches (metatables are not copied):
--- plain data only, such as a cached row with decoded JSON columns.
---@param t table
---@return table
function Helpers.deepCopy(t)
    return deepCopyValue(t, {})
end

-- ─── Time ──────────────────────────────────────────────────────────

--- Current UTC time in MySQL DATETIME format, as written to the
--- created_at / updated_at / deleted_at columns.
---@return string
function Helpers.nowUtc()
    return os.date("!%Y-%m-%d %H:%M:%S")
end

-- ─── Sorted keys ───────────────────────────────────────────────────
-- Sorting is what keeps the generated SQL (and so the cache keys) stable.
-- A fresh array is returned on every call: callers may modify it.
-- Callers only sort column or method names: any other key is refused before the sort,
-- which could not compare a number with a string.

---@param t table
---@return string[]
function Helpers.sortedKeys(t)
    local keys = {}
    local n = 0
    for k in pairs(t) do
        if type(k) ~= "string" then
            Helpers.raise(("Invalid SQL identifier: '%s'"):format(tostring(k)))
        end
        n = n + 1
        keys[n] = k
    end
    if n > 1 then table_sort(keys) end
    return keys
end

-- ─── Caller-facing errors ──────────────────────────────────────────
-- Misuse errors are raised at the first stack frame outside OrvexORM, so
-- the message points at the caller's line instead of into the library.

local getinfo = type(debug) == "table" and debug.getinfo or nil
local LIBRARY_ROOT = getinfo and getinfo(1, "S").source:match("^(.*)utils/helpers%.lua$")
local LIBRARY_DIRS = { "core/", "utils/", "database/", "lib/" }

---@param source string
---@return boolean
local function isLibrarySource(source)
    for _, dir in ipairs(LIBRARY_DIRS) do
        local prefix = LIBRARY_ROOT .. dir
        if source:sub(1, #prefix) == prefix then return true end
    end
    return false
end

--- Stack level (as seen from `Helpers.raise`) of the first caller frame
--- outside the library; 2 (the direct caller) when it cannot be told.
---@return integer
local function callerLevel()
    if not LIBRARY_ROOT then return 3 end
    -- Level 1 is callerLevel, 2 is Helpers.raise, 3 its caller.
    local level = 3
    while true do
        local info = getinfo(level, "S")
        if not info then return 3 end
        if not isLibrarySource(info.source) then return level end
        level = level + 1
    end
end

local ERROR_PREFIX = "[OrvexORM] "

--- Raises `message` at the caller's position (see above), with the
--- "[OrvexORM] " prefix every library error carries.
---@param message string
function Helpers.raise(message)
    if message:sub(1, #ERROR_PREFIX) ~= ERROR_PREFIX then
        message = ERROR_PREFIX .. message
    end
    error(message, callerLevel() - 1)
end

--- `assert` counterpart of `Helpers.raise`.
---@param condition any
---@param message string
function Helpers.ensure(condition, message)
    if not condition then Helpers.raise(message) end
end

-- ─── Bounded identifier caches ─────────────────────────────────────
-- Identifiers can come from clients (keys of a where table), so the caches
-- that remember them are bounded: once full, they start over empty.

--- Entries a cache holds before it is emptied.
local IDENTIFIER_CACHE_LIMIT = 4096
Helpers.IDENTIFIER_CACHE_LIMIT = IDENTIFIER_CACHE_LIMIT

---@alias OrvexBoundedCache { entries: table<string, any>, size: integer, limit: integer }

--- An empty cache for Helpers.cacheStore: read `cache.entries[key]`.
---@param limit? integer entries kept before the cache is emptied (IDENTIFIER_CACHE_LIMIT)
---@return OrvexBoundedCache
function Helpers.boundedCache(limit)
    return { entries = {}, size = 0, limit = limit or IDENTIFIER_CACHE_LIMIT }
end

--- Stores a value, after emptying the cache once it holds `cache.limit` entries.
---@param cache OrvexBoundedCache
---@param key string
---@param value any
function Helpers.cacheStore(cache, key, value)
    if cache.size >= cache.limit then
        cache.entries = {}
        cache.size = 0
    end
    cache.entries[key] = value
    cache.size = cache.size + 1
end

-- ─── Safe identifier cache ─────────────────────────────────────────

local _safeIdentifiers = Helpers.boundedCache()

--- Dot-separated segments of word characters, none of them empty: 'a..b',
--- '.', '.a' or 'a.' would quote to empty `` parts.
---@param name any
---@return boolean
local function isSafeIdentifier(name)
    if type(name) ~= "string" or name == "" then return false end
    for segment in (name .. "."):gmatch("(.-)%.") do
        if not string_match(segment, "^[%w_]+$") then return false end
    end
    return true
end

---@param name string
function Helpers.assertSafeIdentifier(name)
    if _safeIdentifiers.entries[name] then return end
    Helpers.ensure(isSafeIdentifier(name), ("Invalid SQL identifier: '%s'"):format(tostring(name)))
    Helpers.cacheStore(_safeIdentifiers, name, true)
end

---@type table<string, boolean>
Helpers.VALID_OPERATORS = {
    ["="] = true, ["!="] = true, ["<>"] = true,
    [">"] = true, ["<"] = true, [">="] = true, ["<="] = true,
    ["LIKE"] = true, ["NOT LIKE"] = true,
    ["IN"] = true, ["NOT IN"] = true,
    ["BETWEEN"] = true, ["IS"] = true, ["IS NOT"] = true,
}

---@param op string
function Helpers.assertValidOperator(op)
    Helpers.ensure(Helpers.VALID_OPERATORS[string_upper(op)],
        ("Invalid SQL operator: '%s'"):format(tostring(op)))
end

-- ─── Operator markers ──────────────────────────────────────────────
-- A where value is an operator condition only when it was built by
-- `Helpers.op` (exposed as ORM.op / Builder.op). Data decoded from a client
-- (msgpack, JSON) can be shaped like `{ "LIKE", "%" }` but can never carry
-- this metatable, so it cannot turn an equality into another operator.

-- OrvexOpMarker is declared in lib/types/orvexorm.d.lua.

local OP_MARKER = {
    __metatable = "OrvexORM.op",
    __tostring = function(marker)
        return ("ORM.op(%s, %s)"):format(marker.operator, tostring(marker.value))
    end,
}

--- Every marker `Helpers.op` built: the only tables read as operators.
---@type table<OrvexOpMarker, true>
local opMarkers = setmetatable({}, { __mode = "k" })

---@param operator OrvexWhereOperator
---@param value any
---@return OrvexOpMarker
function Helpers.op(operator, value)
    Helpers.ensure(type(operator) == "string" and Helpers.VALID_OPERATORS[string_upper(operator)],
        ("Invalid SQL operator: '%s'"):format(tostring(operator)))
    Helpers.ensure(value ~= nil,
        "ORM.op(): value is nil, use whereNull() / whereNotNull() or ORM.op('IS', 'NULL')")
    local marker = setmetatable({ operator = string_upper(operator), value = value }, OP_MARKER)
    opMarkers[marker] = true
    return marker
end

---@param value any
---@return boolean
function Helpers.isOp(value)
    return opMarkers[value] == true
end

-- ─── NULL sentinel ─────────────────────────────────────────────────

--- `ORM.NULL`: a write value that sets a column to SQL NULL (a nil value
--- is no key at all in a Lua table). Unique and read-only.
Helpers.NULL = setmetatable({}, {
    __metatable = "OrvexORM.NULL",
    __newindex = function() error("[OrvexORM] ORM.NULL is read-only", 2) end,
    __tostring = function() return "ORM.NULL" end,
})

---@param value any
---@return boolean
function Helpers.isNull(value)
    return rawequal(value, Helpers.NULL)
end

-- ─── Numbers ───────────────────────────────────────────────────────

--- A number that is neither NaN nor an infinity: the only numbers MySQL
--- can store and that can be spliced into SQL as a literal.
---@param value any
---@return boolean
function Helpers.isFiniteNumber(value)
    return type(value) == "number" and value == value and value ~= math.huge and value ~= -math.huge
end

-- ─── Where tables ──────────────────────────────────────────────────

--- True when a list has a nil hole: its positive integer keys do not run
--- from 1 to the highest one. `#` and ipairs cannot tell (`#` may return any
--- border, ipairs stops at the first nil), so the keys are counted with pairs.
--- Non-integer keys are ignored.
---@param list table
---@return boolean
function Helpers.hasArrayHole(list)
    local count, highest = 0, 0
    for key in pairs(list) do
        if math.type(key) == "integer" and key >= 1 then
            count = count + 1
            if key > highest then highest = key end
        end
    end
    return count ~= highest
end

--- True when a table is a plain array: every key is one of 1..n, without a
--- nil hole and without a named key. An empty table is a dense array.
---@param list table
---@return boolean
function Helpers.isDenseArray(list)
    local count, highest = 0, 0
    for key in pairs(list) do
        if math.type(key) ~= "integer" or key < 1 then return false end
        count = count + 1
        if key > highest then highest = key end
    end
    return count == highest
end

--- Whether `value` can be called: a function, or a table with a __call
--- metamethod (a FiveM function reference passed through an export).
---@param value any
---@return boolean
function Helpers.isCallable(value)
    if type(value) == "function" then return true end
    local mt = type(value) == "table" and getmetatable(value) or nil
    return type(mt) == "table" and mt.__call ~= nil
end

--- Refuses a where with no condition. An omitted where (nil) means "no
--- filter", but an empty table is usually a lookup whose value was nil
--- (`{ discord = nil }` is `{}` in Lua) and must not match every row; any
--- other value (`false`, a string...) is no where at all.
---@param where any
---@param method string
function Helpers.refuseEmptyWhere(where, method)
    if where == nil then return end
    Helpers.ensure(type(where) == "table", ("%s(): where must be a table, got %s"):format(method, type(where)))
    if next(where) ~= nil then return end
    Helpers.raise(("%s(): empty where (a nil value removes its key); use Model.all() / Model.first() for no filter")
        :format(method))
end

-- ─── LIKE patterns ─────────────────────────────────────────────────

--- Escape character the builder names in every LIKE / NOT LIKE clause.
Helpers.LIKE_ESCAPE_CHAR = "!"

--- Escapes the LIKE wildcards of `text` (`%`, `_`) and the escape
--- character itself (`!`), so it matches literally inside a pattern:
--- `whereLike("name", "%" .. ORM.escapeLike(search) .. "%")`.
---@param text string
---@return string
function Helpers.escapeLike(text)
    Helpers.ensure(type(text) == "string",
        ("escapeLike(): expected a string, got %s"):format(type(text)))
    return (text:gsub("[!%%_]", "!%0"))
end

---@param s string
---@return string `s` without leading and trailing whitespace
function Helpers.trim(s)
    -- Not gsub("%s+$", ""): unanchored, it rescans each inner whitespace run to its end
    -- from every position of the run, quadratic in the run's length. ".*%S" backtracks
    -- once from the end to the last non-space.
    local first = s:find("%S")
    if not first then return "" end
    return (s:match(".*%S", first))
end

-- ─── Statement verbs ───────────────────────────────────────────────
-- Internal, MySQL rules only (utils/sql_lexer.lua): the ORM no longer calls them, it
-- asks the adapter's dialect (dialect:sqlVerb, dialect:isReadStatement), which knows
-- the PostgreSQL rules too. Kept for code that reached them through OrvexHelpers.

--- First keyword of a statement, upper-cased, after leading whitespace, comments
--- and parentheses. `/*! ... */` (MySQL) and `/*M! ... */` (MariaDB) are not
--- comments: the server runs them, so they are not skipped.
---@param sql string
---@return string|nil verb
function Helpers.sqlVerb(sql)
    return SqlLexer.sqlVerb(sql, MYSQL_RULES)
end

---@param verb string|nil as returned by `Helpers.sqlVerb`
---@return boolean
function Helpers.isReadVerb(verb)
    return SqlLexer.isReadVerb(verb)
end

--- Whether a statement returns rows: CALL is a read (procedures usually return
--- rows) and WITH takes the verb of the statement that follows its CTEs.
---@param sql string
---@return boolean
function Helpers.isReadStatement(sql)
    return SqlLexer.isReadStatement(sql, MYSQL_RULES)
end

OrvexHelpers = Helpers
return Helpers
