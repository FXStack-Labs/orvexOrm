-- database/dialects/postgres.lua
-- Dialect of PostgreSQL 14+ (plan 2.0 §2.6, ADR 0002, 0007, 0008). Same API as
-- database/dialects/mysql.lua; the SQL stays canonical in `?`, rewritten to $n by
-- the driver only (ADR 0009). DDL, introspection and migration tracking:
-- database/dialects/postgres_schema.lua.

local Helpers = OrvexHelpers or require("utils.helpers")
local SqlLexer = OrvexSqlLexer or require("utils.sql_lexer")
local WrittenTables = OrvexSqlWrittenTables or require("utils.sql_written_tables")
local Shared = OrvexDialectShared or require("database.dialects.shared")
local Schema = OrvexDialectPostgresSchema or require("database.dialects.postgres_schema")

local LIKE_ESCAPE_CLAUSE = " ESCAPE '" .. Helpers.LIKE_ESCAPE_CHAR .. "'"
--- Quoted identifiers kept; they can come from clients (where keys), so the cache is bounded.
local QUOTED_CACHE_LIMIT = 1024

--- Types a placeholder is cast to when PostgreSQL cannot infer it (`? IS NULL`, `SELECT ?`).
--- Keys are the model field types (OrvexFieldType: string, number, float, boolean, json,
--- date, datetime, timestamp; `auto` is not cast) plus the column types of
--- OrvexColumnSpec. `float` is a model field (DOUBLE in Model.sync), so it is cast to
--- DOUBLE PRECISION: a REAL cast would round the value to 6 digits before the server
--- stores it; a REAL column (spec type float) loses nothing more.
local CAST_TYPES = {
    integer = "INTEGER", number = "INTEGER", bigInteger = "BIGINT", boolean = "BOOLEAN",
    float = "DOUBLE PRECISION", double = "DOUBLE PRECISION", string = "TEXT", text = "TEXT", enum = "TEXT",
    json = "JSONB", date = "DATE", datetime = "TIMESTAMP", timestamp = "TIMESTAMPTZ",
}
local INTEGER_TYPES = { integer = true, number = true, bigInteger = true }

---@type OrvexDialect
local Postgres = {
    name = "postgres",
    lexerRules = SqlLexer.RULES.postgres,
    limits = { maxParams = 65535, maxVarchar = 10485760, maxIdentifierLength = 63 },
    capabilities = {
        returning = true,
        updateDeleteLimit = false,
        transactionalDDL = true,
        statementErrorAbortsTransaction = true,
        upsertConflictTarget = true,
        -- A `string` column is indexed on LOWER(col), to match its case-insensitive equality.
        loweredStringIndexes = true,
    },
    tracking = Schema.TRACKING,
}

for name, method in pairs(Schema) do
    if type(method) == "function" then Postgres[name] = method end
end

-- ─── Identifiers and literals ─────────────────────────────────────

local quoted = Helpers.boundedCache(QUOTED_CACHE_LIMIT)

--- "a"."b", double quotes doubled, `*` kept. Quoted names are case-sensitive. A part
--- longer than 63 bytes is refused: PostgreSQL would truncate it silently, and two
--- long names could then designate the same object.
---@param name string
---@return string
function Postgres:quoteId(name)
    local cached = quoted.entries[name]
    if cached then return cached end
    Helpers.ensure(type(name) == "string" and name ~= "", ("Invalid SQL identifier: '%s'"):format(tostring(name)))
    local parts = {}
    for part in (name .. "."):gmatch("(.-)%.") do
        Shared.checkNameLength(part, self.limits.maxIdentifierLength)
        parts[#parts + 1] = part == "*" and part or ('"' .. part:gsub('"', '""') .. '"')
    end
    local text = table.concat(parts, ".")
    Helpers.cacheStore(quoted, name, text)
    return text
end

-- quoteColumnList lexes the list; memoize it per dialect family (quoting is fixed
-- for every PostgreSQL variant), and hoist the quoteId closure so a cache hit
-- allocates nothing.
local columnListCache = SqlLexer.newColumnListCache()
local function quotePostgresColumnId(name) return Postgres:quoteId(name) end

---@param columns string
---@return string
function Postgres:quoteColumnList(columns)
    return SqlLexer.quoteColumnListCached(columnListCache, columns, self.lexerRules, quotePostgresColumnId)
end

--- E'...' literal: backslashes and quotes escaped, whatever standard_conforming_strings says.
---@param value any
---@return string
function Postgres:quoteLiteral(value)
    local escaped = tostring(value):gsub("\\", "\\\\"):gsub("'", "''")
    return "E'" .. escaped .. "'"
end

---@param value boolean
---@return string
function Postgres:booleanLiteral(value)
    return value and "TRUE" or "FALSE"
end

-- ─── Statements ───────────────────────────────────────────────────

function Postgres:sqlVerb(sql) return SqlLexer.sqlVerb(sql, self.lexerRules) end
function Postgres:isReadStatement(sql) return SqlLexer.isReadStatement(sql, self.lexerRules) end
function Postgres:writtenTables(sql) return WrittenTables.writtenTables(sql, self.lexerRules) end

-- ─── Paging and order ─────────────────────────────────────────────

---@param limit? integer
---@param offset? integer
---@return string
function Postgres:limitOffset(limit, offset)
    Shared.checkPaging(limit, offset)
    local sql = limit ~= nil and (" LIMIT " .. limit) or ""
    if offset ~= nil then sql = sql .. " OFFSET " .. offset end
    return sql
end

--- NULLS FIRST in ASC and NULLS LAST in DESC, the MySQL order.
---@param direction string
---@return string
function Postgres:orderNulls(direction)
    return Shared.direction(direction) == "ASC" and " NULLS FIRST" or " NULLS LAST"
end

-- ─── Inserts and upserts ──────────────────────────────────────────

---@param primaryKey? string
---@return string
function Postgres:returningClause(primaryKey)
    if primaryKey == nil then return "" end
    return " RETURNING " .. self:quoteId(primaryKey)
end

--- insertId set by the driver (insertIdColumn), else the RETURNING row; 0 is no id.
---@param result OrvexResult
---@param primaryKey? string
---@return integer|string|nil
function Postgres:readInsertId(result, primaryKey)
    if not result then return nil end
    local id = result.insertId
    local first = result.rows and result.rows[1]
    if id == nil and primaryKey and first then id = first[primaryKey] end
    if id == 0 then return nil end
    return id
end

--- What follows the table name to insert rows of defaults. DEFAULT VALUES is a single row:
--- several rows come from a SELECT without columns.
---@param count? integer default 1
---@return string
function Postgres:emptyInsertValues(count)
    if count == nil or count == 1 then return "DEFAULT VALUES" end
    return ("SELECT FROM generate_series(1, %d)"):format(count)
end

--- INSERT ... ON CONFLICT (target) DO UPDATE SET c = EXCLUDED.c, or DO NOTHING. A
--- `string` column of the target that is not in the primary key is inferred through
--- its unique LOWER(col) index (postgres_schema.lua), so the target reads
--- ((LOWER("col"))); a primary key column keeps its plain index (ADR 0007, 0008).
---@param tableName string
---@param keys string[]
---@param valuesSql string
---@param updateKeys string[]
---@param conflictKeys string[] required
---@param columnTypes? table<string, string> declared types of the columns
---@param primaryKey? string|string[] primary key column(s): never compared through LOWER
---@return string
function Postgres:upsert(tableName, keys, valuesSql, updateKeys, conflictKeys, columnTypes, primaryKey)
    Shared.checkUpsert(tableName, keys)
    Helpers.ensure(type(conflictKeys) == "table" and #conflictKeys > 0,
        ("upsert('%s') on PostgreSQL needs a conflict target: pass { conflict = { \"column\" } }"):format(tableName))
    local action = "DO NOTHING"
    if updateKeys and #updateKeys > 0 then
        local updates = {}
        for i, key in ipairs(updateKeys) do
            local column = self:quoteId(key)
            updates[i] = column .. " = EXCLUDED." .. column
        end
        action = "DO UPDATE SET " .. table.concat(updates, ", ")
    end
    local lowered = Shared.loweredColumns(columnTypes, primaryKey)
    local target = {}
    for i, key in ipairs(conflictKeys) do
        local column = self:quoteId(key)
        target[i] = lowered[key] and ("(LOWER(" .. column .. "))") or column
    end
    return ("INSERT INTO %s (%s) VALUES %s ON CONFLICT (%s) %s"):format(self:quoteId(tableName),
        Shared.quotedList(self, keys), valuesSql, table.concat(target, ", "), action)
end

-- ─── Text search ──────────────────────────────────────────────────

---@param negated? boolean
---@return string
function Postgres:likeOperator(negated)
    return negated and "NOT ILIKE" or "ILIKE"
end

--- `col ILIKE ?` on a `string` column, `col LIKE ?` (case-sensitive) on an `exact_string`
--- one, and `CAST(col AS TEXT) ILIKE ?` on any other or unknown column: PostgreSQL has no
--- LIKE on numbers or dates, where MySQL compares their text.
---@param column string quoted column
---@param negated? boolean
---@param declaredType? string declared type of the column, when known
---@return string
function Postgres:likeClause(column, negated, declaredType)
    if declaredType == "exact_string" then
        return column .. (negated and " NOT LIKE ?" or " LIKE ?") .. LIKE_ESCAPE_CLAUSE
    end
    local target = declaredType == "string" and column or ("CAST(" .. column .. " AS TEXT)")
    return target .. " " .. self:likeOperator(negated) .. " ?" .. LIKE_ESCAPE_CLAUSE
end

--- Studio search: the pattern is escaped with Helpers.escapeLike by the caller.
---@param column string quoted column
---@return string
function Postgres:textContains(column)
    return "CAST(" .. column .. " AS TEXT) ILIKE ?" .. LIKE_ESCAPE_CLAUSE
end

--- LOWER(col) = LOWER(?): case-insensitive like the MySQL collations (ADR 0007).
---@param column string quoted column
---@param op "="|"!="|"<>"|"IN"|"NOT IN"
---@param count? integer
---@return string
function Postgres:stringEquals(column, op, count)
    local upper, isList = Shared.equalityOperator(op, count)
    if isList then return ("LOWER(%s) %s (%s)"):format(column, upper, Shared.repeatList(count, "LOWER(?)")) end
    return ("LOWER(%s) %s LOWER(?)"):format(column, upper)
end

-- ─── Parameters ───────────────────────────────────────────────────

---@param value any
---@return any
function Postgres:normalizeBoolParam(value)
    if value == 1 then return true end
    if value == 0 then return false end
    return value
end

--- PostgreSQL refuses boolean = integer: 0 / 1 for a boolean column become booleans,
--- a boolean for an integer column (MySQL TINYINT style) becomes 0 / 1.
---@param value any
---@param declaredType? string
---@return any
function Postgres:normalizeParam(value, declaredType)
    if declaredType == "boolean" then return self:normalizeBoolParam(value) end
    if INTEGER_TYPES[declaredType] and type(value) == "boolean" then return value and 1 or 0 end
    return value
end

--- CAST(? AS type) for a known declared type, `?` otherwise.
---@param declaredType? string
---@return string
function Postgres:castParam(declaredType)
    local sqlType = CAST_TYPES[declaredType]
    return sqlType and ("CAST(? AS " .. sqlType .. ")") or "?"
end

OrvexDialectPostgres = Postgres
return Postgres
