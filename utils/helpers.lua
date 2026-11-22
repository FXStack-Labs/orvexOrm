-- utils/helpers.lua

local SqlLexer = OrvexSqlLexer or require("utils.sql_lexer")
local MYSQL_RULES = SqlLexer.RULES.mysql

local table_sort = table.sort
local type = type
local tostring = tostring
local string_match = string.match
local string_upper = string.upper
local string_rep = string.rep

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

---@param t table
---@return string[]
function Helpers.sortedKeys(t)
    local keys = {}
    local n = 0
    for k in pairs(t) do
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

---@return { entries: table<string, any>, size: integer }
local function boundedCache()
    return { entries = {}, size = 0 }
end

---@param cache { entries: table<string, any>, size: integer }
---@param key string
---@param value any
local function cacheStore(cache, key, value)
    if cache.size >= IDENTIFIER_CACHE_LIMIT then
        cache.entries = {}
        cache.size = 0
    end
    cache.entries[key] = value
    cache.size = cache.size + 1
end

-- ─── Safe identifier cache ─────────────────────────────────────────

local _safeIdentifiers = boundedCache()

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
    cacheStore(_safeIdentifiers, name, true)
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

-- ─── Bound values ──────────────────────────────────────────────────

--- What a bound where value must be: anything else (a table a client sent,
--- a function...) would be formatted by the driver, not compared as data.
---@param value any
---@return boolean ok
---@return string|nil problem
local function checkBindable(value)
    local kind = type(value)
    if kind == "string" or kind == "boolean" then return true end
    if kind == "number" then
        if not Helpers.isFiniteNumber(value) then return false, "a finite number" end
        return true
    end
    return false, "a string, number or boolean"
end

--- A string, boolean or finite number: a value the driver binds as data.
---@param value any
---@return boolean
function Helpers.isBindable(value)
    return (checkBindable(value))
end

--- Raises unless `value` can be bound as a where parameter. ORM.NULL gets
--- its own message: it is a write value, never a bound parameter.
---@param value any
---@param label string what the value is, e.g. "where('identifier')"
function Helpers.ensureBindable(value, label)
    Helpers.ensure(not Helpers.isNull(value),
        ("%s: ORM.NULL is only a write value; use whereNull() in a where, or write NULL in raw SQL"):format(label))
    local ok, expected = checkBindable(value)
    if ok then return end
    Helpers.raise(("%s: the value must be %s, got %s"):format(label, expected, type(value)))
end

-- ─── Binary values ─────────────────────────────────────────────────

--- Key of the ORM.binary() marker: `{ __orvex_b64 = "<base64>" }` (database/result.lua).
--- Raw bytes do not survive the FiveM bridge, so binary values travel as base64.
Helpers.BINARY_KEY = "__orvex_b64"

--- Whether `value` is an ORM.binary() marker: a table holding only the base64 text.
---@param value any
---@return boolean
function Helpers.isBinary(value)
    if type(value) ~= "table" or type(value[Helpers.BINARY_KEY]) ~= "string" then return false end
    return next(value, (next(value))) == nil
end

--- Raises unless `value` can be written: a bindable value or an ORM.binary() marker.
---@param value any
---@param label string
function Helpers.ensureWritable(value, label)
    if Helpers.isBinary(value) then return end
    Helpers.ensureBindable(value, label)
end

--- Named parameters were an oxmysql feature; the driver only binds `?` (plan 2.0 §8.7).
Helpers.NAMED_PARAMS_REFUSED = "named parameters (@name) are not supported in OrvexORM 2.0: "
    .. "use ? placeholders and a params array (see the 2.0 migration guide)"

--- Raises unless every value of a raw statement's params is bindable (or an
--- ORM.binary() marker) and the params form an array without nil hole:
--- `{ 1, nil, 3 }` would leave more placeholders than bound values and shift
--- every later parameter. Named params (`{ ["@id"] = 1 }`) are refused.
---@param params any
---@param label string what the params belong to, e.g. "whereRaw()"
---@return any[] params
function Helpers.ensureBindableParams(params, label)
    Helpers.ensure(type(params) == "table",
        ("%s: params must be a table, got %s"):format(label, type(params)))
    local count, highest = 0, 0
    for key, value in pairs(params) do
        Helpers.ensure(math.type(key) == "integer" and key >= 1, ("%s: %s"):format(label, Helpers.NAMED_PARAMS_REFUSED))
        Helpers.ensureWritable(value, ("%s param %s"):format(label, tostring(key)))
        count = count + 1
        if key > highest then highest = key end
    end
    Helpers.ensure(count == highest, ("%s: the params array has a nil hole"):format(label))
    return params
end

-- ─── Where tables ──────────────────────────────────────────────────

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

-- ─── Identifier quoting ────────────────────────────────────────────

local _quotedIdentifiers = boundedCache()

---@param part string
---@return string
local function quotePart(part)
    if part == "*" then return part end
    return "`" .. part:gsub("`", "``") .. "`"
end

--- Backtick-quotes an identifier so reserved words (group, key, order...)
--- are valid column or table names. Each dot-separated part is quoted on
--- its own (`a.b` -> `a`.`b`) and `*` is left untouched (`t.*` -> `t`.*).
---@param name string
---@return string
function Helpers.quoteId(name)
    local cached = _quotedIdentifiers.entries[name]
    if cached then return cached end
    Helpers.ensure(type(name) == "string" and name ~= "",
        ("Invalid SQL identifier: '%s'"):format(tostring(name)))

    local parts = {}
    for part in (name .. "."):gmatch("(.-)%.") do
        parts[#parts + 1] = quotePart(part)
    end
    local quoted = table.concat(parts, ".")
    cacheStore(_quotedIdentifiers, name, quoted)
    return quoted
end

---@param s string
---@return string `s` without leading and trailing whitespace
function Helpers.trim(s)
    return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

--- Quotes every plain identifier of a comma-separated column list and keeps
--- any other entry (expressions, aliases, functions, literals) verbatim.
--- MySQL rules of utils/sql_lexer.lua (a `\'` inside a literal stays inside it).
---@param columns string
---@return string
function Helpers.quoteColumnList(columns)
    return SqlLexer.quoteColumnList(columns, MYSQL_RULES, Helpers.quoteId)
end

-- ─── SQL string literals ───────────────────────────────────────────

--- Quotes `value` as a MySQL string literal for statements that cannot
--- take placeholders (DDL defaults, ENUM values). Backslashes are escaped
--- first: in the default sql_mode a backslash escapes the next quote.
---@param value any
---@return string
function Helpers.quoteLiteral(value)
    local escaped = tostring(value):gsub("\\", "\\\\"):gsub("'", "''")
    return "'" .. escaped .. "'"
end

-- ─── Statement verbs ───────────────────────────────────────────────
-- MySQL rules of utils/sql_lexer.lua; the dialects call the lexer with their own.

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

-- ─── Placeholder cache ─────────────────────────────────────────────

local _placeholderCache = {}

---@param n integer
---@return string
function Helpers.placeholders(n)
    local cached = _placeholderCache[n]
    if cached then return cached end
    local s = string_rep("?, ", n):sub(1, -3)
    _placeholderCache[n] = s
    return s
end

OrvexHelpers = Helpers
return Helpers
