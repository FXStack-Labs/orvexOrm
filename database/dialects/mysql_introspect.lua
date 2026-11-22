-- database/dialects/mysql_introspect.lua
-- Introspection of the MySQL / MariaDB dialect (plan 2.0 §2.6): information_schema
-- queries with the table name bound, read into OrvexColumnInfo. Methods mixed into
-- database/dialects/mysql.lua; `self.flavor` (Dialect.forServer) decides how a
-- default is read, since MySQL and MariaDB write them differently.

local Shared = OrvexDialectShared or require("database.dialects.shared")
local SqlLexer = OrvexSqlLexer or require("utils.sql_lexer")

local MYSQL_RULES = SqlLexer.RULES.mysql

---@class OrvexDialectMySQLIntrospect
local Introspect = {}

local LOGICAL_TYPES = {
    tinyint = "integer", smallint = "integer", mediumint = "integer", int = "integer", integer = "integer",
    bigint = "bigInteger", varchar = "string", char = "string", text = "text", tinytext = "text",
    mediumtext = "text", longtext = "text", json = "json", float = "float", double = "double",
    real = "double", decimal = "decimal", numeric = "decimal", date = "date", datetime = "datetime",
    timestamp = "timestamp", enum = "enum", set = "set", blob = "binary", tinyblob = "binary",
    mediumblob = "binary", longblob = "binary", binary = "binary", varbinary = "binary",
}
--- Defaults that are expressions whatever the engine wrote around them.
local KNOWN_EXPRESSIONS = { "^current_timestamp$", "^current_timestamp%(%d?%)$" }
local GENERATED_MARKS = { "virtual generated", "stored generated", "persistent generated" }

---@param row table
---@return string
local function logicalType(row)
    local rawType = tostring(row.column_type or ""):lower()
    -- tinyint(1) [unsigned] [zerofill] and bit(1) hold a boolean (1.x read them so too).
    if rawType:match("^tinyint%(1%)[%a ]*$") or rawType == "bit(1)" then return "boolean" end
    local base = tostring(row.data_type or rawType:match("^%a+") or ""):lower()
    return LOGICAL_TYPES[base] or base
end

---@param text string
---@return boolean
local function knownExpression(text)
    local lower = text:lower()
    for _, form in ipairs(KNOWN_EXPRESSIONS) do
        if lower:match(form) then return true end
    end
    return false
end

--- Default as stored by information_schema. MySQL 8 never quotes a literal and flags
--- expressions with DEFAULT_GENERATED: an unquoted default without the flag is a
--- string, never SQL. MariaDB (10.2.7+) quotes literals and writes NULL: an unquoted,
--- non-numeric default is an expression. An unknown engine only takes
--- CURRENT_TIMESTAMP[(n)] as an expression.
---@param row table
---@param flavor? "mysql"|"mariadb"
---@return string|nil default
---@return boolean isExpression
local function readDefault(row, flavor)
    local raw = row.column_default
    if raw == nil then return nil, false end
    raw = tostring(raw)
    local generated = tostring(row.extra or ""):upper():find("DEFAULT_GENERATED", 1, true) ~= nil
    if flavor == "mysql" then return raw, generated end
    if raw == "NULL" then return nil, false end
    if raw:match("^'.*'$") then return SqlLexer.stringList(raw, MYSQL_RULES)[1], false end
    if generated then return raw, true end
    if raw:match("^%-?%d+%.?%d*$") then return raw, false end
    if flavor == "mariadb" then return raw, true end
    return raw, knownExpression(raw)
end

---@param value any
---@return string|nil
local function nonEmpty(value)
    if value == nil or value == "" then return nil end
    return tostring(value)
end

---@param extra string lower-cased EXTRA
---@return boolean
local function isGenerated(extra)
    for _, mark in ipairs(GENERATED_MARKS) do
        if extra:find(mark, 1, true) then return true end
    end
    return false
end

---@param row table
---@param flavor? "mysql"|"mariadb"
---@return OrvexColumnInfo
local function readColumn(row, flavor)
    local extra = tostring(row.extra or ""):lower()
    local default, isExpression = readDefault(row, flavor)
    local onUpdate = extra:match("on update (current_timestamp%(%d?%))") or extra:match("on update (current_timestamp)")
    local info = {
        name = row.column_name, rawType = row.column_type, type = logicalType(row),
        nullable = Shared.yes(row.is_nullable), default = default, defaultIsExpression = isExpression,
        primary = row.column_key == "PRI", autoIncrement = extra:find("auto_increment", 1, true) ~= nil,
        onUpdateCurrentTimestamp = onUpdate ~= nil, onUpdateExpression = onUpdate,
        charset = nonEmpty(row.character_set_name), collation = nonEmpty(row.collation_name),
        comment = nonEmpty(row.column_comment), invisible = extra:find("invisible", 1, true) ~= nil or nil,
        generationExpression = nonEmpty(row.generation_expression),
    }
    -- A generated column whose expression was not read is still reported as generated.
    if info.generationExpression == nil and isGenerated(extra) then info.generationExpression = extra end
    -- MariaDB stores JSON as LONGTEXT with a json_valid() column check (columnsQuery reads it).
    if Shared.yes(row.is_json) or row.is_json == "1" then info.type = "json" end
    if info.type == "enum" or info.type == "set" then info.enumValues = SqlLexer.stringList(row.column_type, MYSQL_RULES) end
    return info
end

---@return string sql
---@return any[] params
---@return fun(rows: table[]): string[] read
function Introspect:listTablesQuery()
    return "SELECT TABLE_NAME AS table_name FROM information_schema.TABLES WHERE TABLE_SCHEMA = DATABASE() "
        .. "AND TABLE_TYPE = 'BASE TABLE' ORDER BY TABLE_NAME", {}, function(rows)
        local names = {}
        for i, row in ipairs(rows) do names[i] = row.table_name end
        return names
    end
end

--- MariaDB (10.3.10+): whether a json_valid(`col`) column check exists, since its JSON
--- type is a LONGTEXT alias. MySQL 8 has a real JSON type and no TABLE_NAME there.
local MARIADB_JSON_CHECK = ", EXISTS (SELECT 1 FROM information_schema.CHECK_CONSTRAINTS cc "
    .. "WHERE cc.CONSTRAINT_SCHEMA = c.TABLE_SCHEMA AND cc.TABLE_NAME = c.TABLE_NAME "
    .. "AND cc.CHECK_CLAUSE = CONCAT('json_valid(`', c.COLUMN_NAME, '`)')) AS is_json"

--- Columns of a table, the table name bound (never spliced into the SQL).
---@param tableName string
---@return string sql
---@return any[] params
---@return fun(rows: table[]): OrvexColumnInfo[] read
function Introspect:columnsQuery(tableName)
    local flavor = self.flavor
    return "SELECT COLUMN_NAME AS column_name, COLUMN_TYPE AS column_type, DATA_TYPE AS data_type, "
        .. "IS_NULLABLE AS is_nullable, COLUMN_DEFAULT AS column_default, COLUMN_KEY AS column_key, EXTRA AS extra, "
        .. "CHARACTER_SET_NAME AS character_set_name, COLLATION_NAME AS collation_name, "
        .. "COLUMN_COMMENT AS column_comment, GENERATION_EXPRESSION AS generation_expression"
        .. (flavor == "mariadb" and MARIADB_JSON_CHECK or "")
        .. " FROM information_schema.COLUMNS" .. (flavor == "mariadb" and " c" or "") .. " WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = ? ORDER BY ORDINAL_POSITION",
        { tableName }, function(rows)
            local columns = {}
            for i, row in ipairs(rows) do columns[i] = readColumn(row, flavor) end
            return columns
        end
end

---@param tableName string
---@param column string
---@return string sql
---@return any[] params
function Introspect:columnExistsQuery(tableName, column)
    return "SELECT COLUMN_NAME AS column_name FROM information_schema.COLUMNS WHERE TABLE_SCHEMA = DATABASE() "
        .. "AND TABLE_NAME = ? AND COLUMN_NAME = ?", { tableName, column }
end

OrvexDialectMySQLIntrospect = Introspect
return Introspect
