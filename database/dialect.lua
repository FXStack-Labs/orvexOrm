-- database/dialect.lua
-- Registry of the SQL dialects (plan 2.0 §2.6, ADR 0002): mysql (MySQL 8+, MariaDB
-- 10.4+) and postgres (PostgreSQL 14+). A dialect is chosen from the connection
-- string scheme (synchronous), from a driver, or from the driver info once the
-- database answered (Dialect.forServer adds the engine and its version).
-- Dialect.validate checks that a dialect implements the whole API.

local Helpers = OrvexHelpers or require("utils.helpers")
local MySQL = OrvexDialectMySQL or require("database.dialects.mysql")
local Postgres = OrvexDialectPostgres or require("database.dialects.postgres")

local ensure = Helpers.ensure

---@class OrvexDialectRegistry
local Dialect = {}

--- Methods every dialect implements (called with `:`).
Dialect.REQUIRED_METHODS = {
    "quoteId", "quoteColumnList", "quoteLiteral", "booleanLiteral",
    "sqlVerb", "isReadStatement", "writtenTables",
    "limitOffset", "orderNulls",
    "returningClause", "readInsertId", "emptyInsertValues", "upsert",
    "likeOperator", "likeClause", "textContains", "stringEquals",
    "normalizeBoolParam", "normalizeParam", "castParam",
    "columnDefinition", "createTable", "alterTable", "changeColumn", "dropTable",
    "listTablesQuery", "columnsQuery", "columnExistsQuery",
}
Dialect.REQUIRED_CAPABILITIES = {
    "returning", "updateDeleteLimit", "transactionalDDL", "statementErrorAbortsTransaction", "upsertConflictTarget",
    "loweredStringIndexes",
}
Dialect.REQUIRED_TRACKING = {
    "createTableSQL", "resourceColumnExistsSQL", "addResourceColumnSQL", "finishedColumnExistsSQL",
    "addFinishedColumnSQL", "recordSQL", "finishSQL", "finishedLiteral",
    "unrecordSQL", "setBatchSQL", "readRecordsSQL",
}
Dialect.REQUIRED_LIMITS = { "maxParams", "maxVarchar", "maxIdentifierLength" }

local ALIASES = { mysql = "mysql", mariadb = "mysql", postgres = "postgres", postgresql = "postgres" }

---@type table<string, OrvexDialect>
local registry = {}

-- ─── Validation and registration ──────────────────────────────────

---@param group any
---@param keys string[]
---@param expected string Lua type of each field
---@param prefix string
---@param missing string[] appended in place
local function collectMissing(group, keys, expected, prefix, missing)
    for _, key in ipairs(keys) do
        if type(group) ~= "table" or type(group[key]) ~= expected then missing[#missing + 1] = prefix .. key end
    end
end

--- Raises unless `d` implements the whole dialect API; returns it otherwise.
---@param d any
---@return OrvexDialect
function Dialect.validate(d)
    ensure(type(d) == "table", ("a dialect must be a table, got %s"):format(type(d)))
    local missing = {}
    if type(d.name) ~= "string" then missing[1] = "name" end
    collectMissing(d, Dialect.REQUIRED_METHODS, "function", "", missing)
    collectMissing(d.capabilities, Dialect.REQUIRED_CAPABILITIES, "boolean", "capabilities.", missing)
    collectMissing(d.tracking, Dialect.REQUIRED_TRACKING, "string", "tracking.", missing)
    collectMissing(d.limits, Dialect.REQUIRED_LIMITS, "number", "limits.", missing)
    if type(d.lexerRules) ~= "table" then missing[#missing + 1] = "lexerRules" end
    ensure(#missing == 0, ("dialect '%s' is incomplete, missing: %s"):format(tostring(d.name), table.concat(missing, ", ")))
    return d
end

---@param d OrvexDialect
---@return OrvexDialect
function Dialect.register(d)
    Dialect.validate(d)
    registry[d.name] = d
    return d
end

-- ─── Lookup ───────────────────────────────────────────────────────

--- Dialect by name; mariadb and postgresql are aliases.
---@param name string
---@return OrvexDialect
function Dialect.get(name)
    local key = type(name) == "string" and ALIASES[name:lower()] or nil
    local d = key and registry[key] or (type(name) == "string" and registry[name:lower()]) or nil
    ensure(d ~= nil, ("unknown dialect '%s' (expected mysql, mariadb, postgres or postgresql)"):format(tostring(name)))
    return d
end

---@return string[]
function Dialect.names()
    local names = {}
    for name in pairs(registry) do names[#names + 1] = name end
    table.sort(names)
    return names
end

---@return OrvexDialect
function Dialect.default()
    return registry.mysql
end

--- A dialect, a dialect name, or nil for the default.
---@param value OrvexDialect|string|nil
---@return OrvexDialect
function Dialect.resolve(value)
    if value == nil then return Dialect.default() end
    if type(value) == "string" then return Dialect.get(value) end
    return Dialect.validate(value)
end

--- Dialect named by a connection string: postgres:// or postgresql:// is postgres,
--- anything else (mysql://, mariadb://, the key=value form) is mysql.
---@param text string|nil
---@return OrvexDialect
function Dialect.fromConnectionString(text)
    local scheme = (tostring(text or ""):match("^%s*([%a][%w+.-]*)://") or ""):lower()
    return Dialect.get(ALIASES[scheme] == "postgres" and "postgres" or "mysql")
end

--- Dialect of a driver: driver:dialectName() when it has one (OrvexDriver reads the
--- connection string), mysql otherwise (a custom driver without it).
---@param driver table
---@return OrvexDialect
function Dialect.forDriver(driver)
    if type(driver) == "table" and type(driver.dialectName) == "function" then
        return Dialect.get(driver:dialectName())
    end
    return Dialect.default()
end

--- Dialect of a running server, from the driver info: the dialect of `info.dialect`
--- carrying `flavor` and `serverVersion` (they decide the DDL, e.g. MariaDB 10.4).
---@param info { dialect: string, flavor?: string, serverVersion?: string }
---@return OrvexDialect
function Dialect.forServer(info)
    ensure(type(info) == "table", "Dialect.forServer needs the driver server info")
    local base = Dialect.get(info.dialect)
    return setmetatable({ flavor = info.flavor, serverVersion = info.serverVersion }, { __index = base })
end

Dialect.register(MySQL)
Dialect.register(Postgres)

OrvexDialect = Dialect
return Dialect
