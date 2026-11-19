-- utils/helpers.lua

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

--- Raises unless every value of a raw statement's params is bindable and
--- the positional ones have no nil hole: `{ 1, nil, 3 }` would leave more
--- placeholders than bound values and shift every later parameter. Named
--- params (`{ ["@id"] = 1 }`) are checked too.
---@param params any
---@param label string what the params belong to, e.g. "whereRaw()"
---@return any[] params
function Helpers.ensureBindableParams(params, label)
    Helpers.ensure(type(params) == "table",
        ("%s: params must be a table, got %s"):format(label, type(params)))
    local count, highest = 0, 0
    for key, value in pairs(params) do
        Helpers.ensureBindable(value, ("%s param %s"):format(label, tostring(key)))
        if math.type(key) == "integer" then
            count = count + 1
            if key > highest then highest = key end
        end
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

local trim = Helpers.trim

--- Calls `visit(i, c)` for every character of `text` that is outside
--- quotes and parentheses (the parentheses themselves are not visited).
---@param text string
---@param visit fun(i: integer, c: string)
local function eachTopLevelChar(text, visit)
    local depth, quote = 0, nil
    for i = 1, #text do
        local c = text:sub(i, i)
        if quote then
            if c == quote then quote = nil end
        elseif c == "'" or c == '"' or c == "`" then
            quote = c
        elseif c == "(" then
            depth = depth + 1
        elseif c == ")" then
            depth = depth - 1
        elseif depth == 0 then
            visit(i, c)
        end
    end
end

--- Splits on commas that are outside parentheses and quotes.
---@param list string
---@return string[]
local function splitTopLevel(list)
    local entries, start = {}, 1
    eachTopLevelChar(list, function(i, c)
        if c ~= "," then return end
        entries[#entries + 1] = list:sub(start, i - 1)
        start = i + 1
    end)
    entries[#entries + 1] = list:sub(start)
    return entries
end

--- Bare words that are SQL literals or niladic functions, not columns.
local SQL_BARE_KEYWORDS = {
    NULL = true, TRUE = true, FALSE = true, DEFAULT = true,
    CURRENT_DATE = true, CURRENT_TIME = true, CURRENT_TIMESTAMP = true,
    CURRENT_USER = true, LOCALTIME = true, LOCALTIMESTAMP = true,
}

---@param column string
---@return boolean
local function isPlainColumn(column)
    if column == "*" then return true end
    if SQL_BARE_KEYWORDS[column:upper()] then return false end
    local name = string_match(column, "^[%a_][%w_]*$")
        or string_match(column, "^[%a_][%w_]*%.[%a_][%w_]*$")
        or string_match(column, "^[%a_][%w_]*%.%*$")
    return name ~= nil
end

--- Quotes every plain identifier of a comma-separated column list and keeps
--- any other entry (expressions, aliases, functions, literals) verbatim.
---@param columns string
---@return string
function Helpers.quoteColumnList(columns)
    local out = {}
    for i, entry in ipairs(splitTopLevel(columns)) do
        local column = trim(entry)
        out[i] = isPlainColumn(column) and Helpers.quoteId(column) or column
    end
    return table.concat(out, ", ")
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

--- Statements that return rows. WITH (common table expressions) is routed
--- as a read; core/query.lua still checks it for a write verb.
local READ_VERBS = { SELECT = true, SHOW = true, DESCRIBE = true, DESC = true, EXPLAIN = true, WITH = true }

--- Position just after the comment that starts at `pos`, or nil when no
--- comment starts there. `/*! ... */` (MySQL) and `/*M! ... */` (MariaDB)
--- are not comments: the server runs them.
--- An unterminated `/*` is not skipped either.
---@param sql string
---@param pos integer
---@return integer|nil
local function commentEnd(sql, pos)
    if sql:find("^/%*", pos) and not sql:find("^/%*M?!", pos) then
        local _, close = sql:find("*/", pos + 2, true)
        return close and close + 1
    end
    if sql:find("^%-%-%s", pos) or sql:find("^#", pos) then
        local newline = sql:find("\n", pos, true)
        return newline and newline + 1 or #sql + 1
    end
    return nil
end

--- Position of the first keyword: after leading whitespace, comments and
--- the parentheses that open `(SELECT ...) UNION (SELECT ...)`.
---@param sql string
---@return integer
local function statementStart(sql)
    local pos = string_match(sql, "^[%s(]*()")
    local after = commentEnd(sql, pos)
    while after do
        pos = string_match(sql, "^[%s(]*()", after)
        after = commentEnd(sql, pos)
    end
    return pos
end

--- First keyword of a statement, upper-cased (see `statementStart`).
---@param sql string
---@return string|nil verb
function Helpers.sqlVerb(sql)
    local verb = string_match(sql, "^(%a+)", statementStart(sql))
    return verb and string_upper(verb) or nil
end

---@param verb string|nil as returned by `Helpers.sqlVerb`
---@return boolean
function Helpers.isReadVerb(verb)
    return READ_VERBS[verb] == true
end

--- Keywords that can start the statement a WITH clause introduces.
local CTE_STATEMENT_VERBS = { SELECT = true, UPDATE = true, DELETE = true, INSERT = true, REPLACE = true }

--- Verb of the statement after the common table expressions: the first
--- statement keyword outside parentheses and quotes (CTE bodies and
--- quoted names are skipped).
---@param sql string
---@return string|nil
local function cteStatementVerb(sql)
    local topLevel = {}
    eachTopLevelChar(sql, function(i, c) topLevel[i] = c end)
    for i = 1, #sql do topLevel[i] = topLevel[i] or " " end
    for word in string_upper(table.concat(topLevel)):gmatch("[%a_][%w_]*") do
        if CTE_STATEMENT_VERBS[word] then return word end
    end
    return nil
end

--- Whether a statement returns rows, for drivers that route reads and
--- writes to different calls (mysql-async): leading comments are skipped,
--- CALL is a read (procedures usually return rows) and WITH takes the verb
--- of the statement that follows its CTEs (a read when it cannot be told).
---@param sql string
---@return boolean
function Helpers.isReadStatement(sql)
    local verb = Helpers.sqlVerb(sql)
    if verb == "CALL" then return true end
    if verb == "WITH" then verb = cteStatementVerb(sql) or verb end
    return Helpers.isReadVerb(verb)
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
