-- database/dialects/mysql.lua
-- Dialect of MySQL 8+ and MariaDB 10.4+ (plan 2.0 §2.6, ADR 0002): a table of pure
-- functions, called with `:`, that reproduces the SQL OrvexORM 1.x writes. The
-- engine (`flavor`) and its version only matter to the DDL: see Dialect.forServer.
-- DDL, introspection and migration tracking: database/dialects/mysql_schema.lua.

local Helpers = OrvexHelpers or require("utils.helpers")
local SqlLexer = OrvexSqlLexer or require("utils.sql_lexer")
local WrittenTables = OrvexSqlWrittenTables or require("utils.sql_written_tables")
local Shared = OrvexDialectShared or require("database.dialects.shared")
local Schema = OrvexDialectMySQLSchema or require("database.dialects.mysql_schema")

--- MySQL has no "OFFSET without LIMIT": the documented idiom is the largest
--- BIGINT UNSIGNED value as LIMIT.
local UNBOUNDED_LIMIT = "18446744073709551615"
local LIKE_ESCAPE_CLAUSE = " ESCAPE '" .. Helpers.LIKE_ESCAPE_CHAR .. "'"

---@class OrvexDialect
---@field name "mysql"|"postgres"
---@field flavor? "mysql"|"mariadb"|"postgres" engine of a server variant (Dialect.forServer)
---@field serverVersion? string version of a server variant
---@field lexerRules OrvexLexerRules
---@field limits { maxParams: integer, maxVarchar: integer, maxIdentifierLength: integer }
---@field capabilities { returning: boolean, updateDeleteLimit: boolean, transactionalDDL: boolean, statementErrorAbortsTransaction: boolean, upsertConflictTarget: boolean, loweredStringIndexes: boolean }
---@field tracking { createTableSQL: string, resourceColumnExistsSQL: string, addResourceColumnSQL: string, recordSQL: string, unrecordSQL: string, setBatchSQL: string, readRecordsSQL: string }
local MySQL = {
    name = "mysql",
    lexerRules = SqlLexer.RULES.mysql,
    limits = { maxParams = 65535, maxVarchar = 65535, maxIdentifierLength = 64 },
    capabilities = {
        returning = false,
        updateDeleteLimit = true,
        transactionalDDL = false,
        statementErrorAbortsTransaction = false,
        upsertConflictTarget = false,
        -- The utf8mb4 collation already ignores case: indexes stay on the plain column.
        loweredStringIndexes = false,
    },
    tracking = Schema.TRACKING,
}

for name, method in pairs(Schema) do
    if type(method) == "function" then MySQL[name] = method end
end

-- ─── Identifiers and literals ─────────────────────────────────────

--- Quoted identifiers; they can come from clients (where keys), so the cache is bounded.
local quoted = Helpers.boundedCache()

---@param part string
---@return string
local function quotePart(part)
    if part == "*" then return part end
    return "`" .. part:gsub("`", "``") .. "`"
end

--- `a`.`b`, backticks doubled, `*` kept (`t.*` -> `t`.*), so reserved words (group, key,
--- order...) are valid names.
---@param name string
---@return string
function MySQL:quoteId(name)
    local cached = quoted.entries[name]
    if cached then return cached end
    Helpers.ensure(type(name) == "string" and name ~= "", ("Invalid SQL identifier: '%s'"):format(tostring(name)))
    local parts = {}
    for part in (name .. "."):gmatch("(.-)%.") do parts[#parts + 1] = quotePart(part) end
    local text = table.concat(parts, ".")
    Helpers.cacheStore(quoted, name, text)
    return text
end

-- quoteColumnList lexes the list; memoize it per dialect family (quoting is fixed
-- for every MySQL/MariaDB variant), and hoist the quoteId closure so a cache hit
-- allocates nothing.
local columnListCache = SqlLexer.newColumnListCache()
local function quoteMySQLColumnId(name) return MySQL:quoteId(name) end

---@param columns string
---@return string
function MySQL:quoteColumnList(columns)
    return SqlLexer.quoteColumnListCached(columnListCache, columns, self.lexerRules, quoteMySQLColumnId)
end

--- String literal for statements that cannot take placeholders (DDL defaults, ENUM
--- values): backslashes doubled first (default sql_mode), then quotes.
---@param value any
---@return string
function MySQL:quoteLiteral(value)
    local escaped = tostring(value):gsub("\\", "\\\\"):gsub("'", "''")
    return "'" .. escaped .. "'"
end

---@param value boolean
---@return string
function MySQL:booleanLiteral(value)
    return value and "1" or "0"
end

-- ─── Statements ───────────────────────────────────────────────────

function MySQL:sqlVerb(sql) return SqlLexer.sqlVerb(sql, self.lexerRules) end
function MySQL:isReadStatement(sql) return SqlLexer.isReadStatement(sql, self.lexerRules) end
function MySQL:writtenTables(sql) return WrittenTables.writtenTables(sql, self.lexerRules) end

-- ─── Paging and order ─────────────────────────────────────────────

--- " LIMIT n", " LIMIT n OFFSET m", or the unbounded LIMIT before a lone OFFSET.
---@param limit? integer
---@param offset? integer
---@return string
function MySQL:limitOffset(limit, offset)
    Shared.checkPaging(limit, offset)
    if limit == nil and offset == nil then return "" end
    local sql = " LIMIT " .. (limit ~= nil and tostring(limit) or UNBOUNDED_LIMIT)
    if offset ~= nil then sql = sql .. " OFFSET " .. offset end
    return sql
end

--- Suffix after ASC / DESC: MySQL already sorts NULL first in ASC, last in DESC.
---@param direction string
---@return string
function MySQL:orderNulls(direction)
    Shared.direction(direction)
    return ""
end

-- ─── Inserts and upserts ──────────────────────────────────────────

---@param primaryKey? string
---@return string
function MySQL:returningClause(primaryKey)
    return ""
end

--- Generated id of an INSERT; 0 (no AUTO_INCREMENT) is no id.
---@param result OrvexResult
---@param primaryKey? string
---@return integer|string|nil
function MySQL:readInsertId(result, primaryKey)
    local id = result and result.insertId
    if id == 0 then return nil end
    return id
end

--- What follows the table name to insert rows of defaults.
---@param count? integer default 1
---@return string
function MySQL:emptyInsertValues(count)
    return "() VALUES ()" .. (", ()"):rep((count or 1) - 1)
end

--- INSERT ... ON DUPLICATE KEY UPDATE c = VALUES(c): reacts to any unique key, so
--- `conflictKeys` cannot be enforced (ADR 0008). Nothing to update: `first = first`.
---@param tableName string
---@param keys string[] inserted columns
---@param valuesSql string "(?, ?), (?, ?)"
---@param updateKeys string[] columns updated on conflict
---@param conflictKeys? string[] conflict target (only its first column is used, as the no-op)
---@param columnTypes? table<string, string> declared column types (used by PostgreSQL only)
---@param primaryKey? string|string[] primary key column(s) (used by PostgreSQL only)
---@return string
function MySQL:upsert(tableName, keys, valuesSql, updateKeys, conflictKeys, columnTypes, primaryKey)
    Shared.checkUpsert(tableName, keys)
    local updates = {}
    for i, key in ipairs(updateKeys or {}) do
        local column = self:quoteId(key)
        updates[i] = column .. " = VALUES(" .. column .. ")"
    end
    if #updates == 0 then
        local noop = self:quoteId((conflictKeys and conflictKeys[1]) or keys[1])
        updates[1] = noop .. " = " .. noop
    end
    return ("INSERT INTO %s (%s) VALUES %s ON DUPLICATE KEY UPDATE %s"):format(
        self:quoteId(tableName), Shared.quotedList(self, keys), valuesSql, table.concat(updates, ", "))
end

-- ─── Text search ──────────────────────────────────────────────────

---@param negated? boolean
---@return string
function MySQL:likeOperator(negated)
    return negated and "NOT LIKE" or "LIKE"
end

--- `col LIKE ? ESCAPE '!'` (the escape character of Helpers.escapeLike), whatever the
--- column's type: MySQL compares the text of a number or a date, and the column's
--- collation decides the case (utf8mb4_bin for an `exact_string` column).
---@param column string quoted column
---@param negated? boolean
---@param _declaredType? string unused: the collation decides
---@return string
function MySQL:likeClause(column, negated, _declaredType)
    return column .. " " .. self:likeOperator(negated) .. " ?" .. LIKE_ESCAPE_CLAUSE
end

--- Studio search: the default collations already ignore case; the pattern is escaped
--- with Helpers.escapeLike by the caller.
---@param column string quoted column
---@return string
function MySQL:textContains(column)
    return column .. " LIKE ?" .. LIKE_ESCAPE_CLAUSE
end

--- Equality on a text column: the default collations already ignore case.
---@param column string quoted column
---@param op "="|"!="|"<>"|"IN"|"NOT IN"
---@param count? integer values of an IN list
---@return string
function MySQL:stringEquals(column, op, count)
    local upper, isList = Shared.equalityOperator(op, count)
    if isList then return ("%s %s (%s)"):format(column, upper, Shared.repeatList(count, "?")) end
    return column .. " " .. upper .. " ?"
end

-- ─── Parameters ───────────────────────────────────────────────────

--- 0 / 1 given for a boolean column become booleans (bound as TINYINT by the driver).
---@param value any
---@return any
function MySQL:normalizeBoolParam(value)
    if value == 1 then return true end
    if value == 0 then return false end
    return value
end

--- The driver binds booleans as integers: nothing to convert.
---@param value any
---@param declaredType? string
---@return any
function MySQL:normalizeParam(value, declaredType)
    return value
end

--- MySQL infers every placeholder type: no cast needed.
---@param declaredType? string
---@return string
function MySQL:castParam(declaredType)
    return "?"
end

OrvexDialectMySQL = MySQL
return MySQL
