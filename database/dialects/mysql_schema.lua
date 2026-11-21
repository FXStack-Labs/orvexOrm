-- database/dialects/mysql_schema.lua
-- DDL, introspection and migration tracking of the MySQL / MariaDB dialect
-- (plan 2.0 §2.6). Methods mixed into database/dialects/mysql.lua; `self` is the
-- dialect or one of its server variants (Dialect.forServer), whose `flavor` and
-- `serverVersion` decide the MariaDB < 10.5.2 RENAME COLUMN fallback.

local Shared = OrvexDialectShared or require("database.dialects.shared")
local SqlLexer = OrvexSqlLexer or require("utils.sql_lexer")
local Logger = OrvexLogger or require("utils.logger")

local MYSQL_RULES = SqlLexer.RULES.mysql
local MAX_VARCHAR_LENGTH = 65535

---@class OrvexDialectMySQLSchema
local Schema = {}

local TYPE_SQL = {
    text = "TEXT", integer = "INT", bigInteger = "BIGINT", float = "FLOAT", double = "DOUBLE",
    boolean = "TINYINT(1)", json = "JSON", date = "DATE", datetime = "DATETIME",
    timestamp = "TIMESTAMP", binary = "BLOB",
}
local INTEGER_TYPES = { integer = true, bigInteger = true }
--- TEXT / JSON / BLOB default only to an expression: DEFAULT ('x') (MySQL 8.0.13+,
--- MariaDB 10.2+); they get no `DEFAULT NULL` either, like TableBuilder:text().
local EXPRESSION_DEFAULT_TYPES = { text = true, json = true, binary = true }

local TABLE_OPTIONS = "ENGINE=InnoDB DEFAULT CHARSET=utf8mb4"

-- ─── Columns ──────────────────────────────────────────────────────

---@param d OrvexDialect
---@param spec OrvexColumnSpec normalized
---@return string
local function typeSQL(d, spec)
    if spec.type == "string" then return ("VARCHAR(%d)"):format(spec.length) end
    if spec.type == "enum" then
        local values = {}
        for i, value in ipairs(spec.enumValues) do values[i] = d:quoteLiteral(value) end
        return ("ENUM(%s)"):format(table.concat(values, ", "))
    end
    return TYPE_SQL[spec.type]
end

---@param d OrvexDialect
---@param spec OrvexColumnSpec normalized
---@return string|nil
local function defaultClause(d, spec)
    if spec.default ~= nil then
        local literal = Shared.defaultLiteral(spec, function(v) return d:quoteLiteral(v) end,
            function(v) return d:booleanLiteral(v) end)
        if EXPRESSION_DEFAULT_TYPES[spec.type] and type(spec.default) ~= "table" then literal = "(" .. literal .. ")" end
        return "DEFAULT " .. literal
    end
    if spec.nullable and not spec.autoIncrement and not EXPRESSION_DEFAULT_TYPES[spec.type] then return "DEFAULT NULL" end
    return nil
end

---@param d OrvexDialect
---@param spec OrvexColumnSpec normalized
---@return string
local function columnSQL(d, spec)
    local parts = { d:quoteId(spec.name), typeSQL(d, spec) }
    if spec.unsigned and INTEGER_TYPES[spec.type] then parts[#parts + 1] = "UNSIGNED" end
    parts[#parts + 1] = spec.nullable and "NULL" or "NOT NULL"
    if spec.autoIncrement then parts[#parts + 1] = "AUTO_INCREMENT" end
    parts[#parts + 1] = defaultClause(d, spec)
    if spec.unique and not spec.primary then parts[#parts + 1] = "UNIQUE" end
    return table.concat(parts, " ")
end

--- Column definition: "`name` TYPE [UNSIGNED] NULL|NOT NULL [AUTO_INCREMENT] [DEFAULT ...] [UNIQUE]".
---@param spec OrvexColumnSpec
---@return string
function Schema:columnDefinition(spec)
    return columnSQL(self, Shared.normalizeSpec(spec, MAX_VARCHAR_LENGTH))
end

-- ─── Tables ───────────────────────────────────────────────────────

---@param index OrvexIndexSpec
---@return string
local function indexName(index)
    Shared.checkIndex(index)
    return index.name or ((index.unique and "uq_" or "idx_") .. table.concat(index.columns, "_"))
end

---@param d OrvexDialect
---@param tableName string
---@param fk OrvexForeignKeySpec
---@return string
local function foreignKeyClause(d, tableName, fk)
    Shared.checkForeignKey(fk)
    return ("CONSTRAINT %s FOREIGN KEY (%s) REFERENCES %s (%s) ON DELETE %s ON UPDATE %s"):format(
        d:quoteId(("fk_%s_%s"):format(tableName, fk.column)), d:quoteId(fk.column),
        d:quoteId(fk.refTable), d:quoteId(fk.refColumn), fk.onDelete, fk.onUpdate)
end

--- CREATE TABLE IF NOT EXISTS with the primary key, indexes and foreign keys inline.
---@param tableName string
---@param specs OrvexColumnSpec[] in column order
---@param indexes? OrvexIndexSpec[]
---@param foreignKeys? OrvexForeignKeySpec[]
---@return string[] one statement
function Schema:createTable(tableName, specs, indexes, foreignKeys)
    local lines, normalized = {}, {}
    for i, spec in ipairs(specs) do
        normalized[i] = Shared.normalizeSpec(spec, MAX_VARCHAR_LENGTH)
        lines[i] = "  " .. columnSQL(self, normalized[i])
    end
    local primary = Shared.primaryColumns(normalized)
    if #primary > 0 then lines[#lines + 1] = "  PRIMARY KEY (" .. Shared.quotedList(self, primary) .. ")" end
    for _, index in ipairs(indexes or {}) do
        lines[#lines + 1] = ("  %s %s (%s)"):format(index.unique and "UNIQUE KEY" or "KEY",
            self:quoteId(indexName(index)), Shared.quotedList(self, index.columns))
    end
    for _, fk in ipairs(foreignKeys or {}) do lines[#lines + 1] = "  " .. foreignKeyClause(self, tableName, fk) end
    return { ("CREATE TABLE IF NOT EXISTS %s (\n%s\n) %s"):format(self:quoteId(tableName), table.concat(lines, ",\n"), TABLE_OPTIONS) }
end

--- Statement that renames a column on MariaDB < 10.5.2, which has no RENAME COLUMN:
--- run later (in the migration thread), it reads the column and repeats its definition.
---@param d OrvexDialect
---@param tableName string
---@param from string
---@param to string
---@return fun(adapter: OrvexAdapter): string
local function deferredRename(d, tableName, from, to)
    return function(adapter)
        local sql, params, read = d:columnsQuery(tableName)
        Logger.query(sql, params)
        for _, column in ipairs(read(adapter:execute(sql, params) or {})) do
            if column.name == from then return d:changeColumn(tableName, from, to, column) end
        end
        error(("[OrvexORM] cannot rename %s.%s: no such column"):format(tableName, from), 0)
    end
end

--- ALTER TABLE statements: added, dropped and renamed columns first, so that indexes
--- and foreign keys can target them. A rename on MariaDB < 10.5.2 is a function
--- (adapter) -> string, run by the migration when it gets there.
---@param tableName string
---@param ops { addColumns?: OrvexColumnSpec[], dropColumns?: string[], renames?: { from: string, to: string }[], indexes?: OrvexIndexSpec[], foreignKeys?: OrvexForeignKeySpec[] }
---@return (string|fun(adapter: OrvexAdapter): string)[]
function Schema:alterTable(tableName, ops)
    local alter = ("ALTER TABLE %s "):format(self:quoteId(tableName))
    local statements = {}
    local function add(clause) statements[#statements + 1] = alter .. clause end
    for _, spec in ipairs(ops.addColumns or {}) do
        local normalized = Shared.normalizeSpec(spec, MAX_VARCHAR_LENGTH)
        add("ADD COLUMN " .. columnSQL(self, normalized) .. (normalized.primary and " PRIMARY KEY" or ""))
    end
    for _, name in ipairs(ops.dropColumns or {}) do add("DROP COLUMN " .. self:quoteId(name)) end
    local noRename = self.flavor == "mariadb" and Shared.versionBelow(self.serverVersion, 10, 5, 2)
    for _, rename in ipairs(ops.renames or {}) do
        if noRename then
            statements[#statements + 1] = deferredRename(self, tableName, rename.from, rename.to)
        else
            add(("RENAME COLUMN %s TO %s"):format(self:quoteId(rename.from), self:quoteId(rename.to)))
        end
    end
    for _, index in ipairs(ops.indexes or {}) do
        add(("%s %s (%s)"):format(index.unique and "ADD UNIQUE INDEX" or "ADD INDEX",
            self:quoteId(indexName(index)), Shared.quotedList(self, index.columns)))
    end
    for _, fk in ipairs(ops.foreignKeys or {}) do add("ADD " .. foreignKeyClause(self, tableName, fk)) end
    return statements
end

--- CHANGE COLUMN that renames `from` to `to` and keeps the definition read by introspection.
---@param tableName string
---@param from string
---@param to string
---@param info OrvexColumnInfo
---@return string
function Schema:changeColumn(tableName, from, to, info)
    local parts = {
        ("ALTER TABLE %s CHANGE COLUMN %s %s"):format(self:quoteId(tableName), self:quoteId(from), self:quoteId(to)),
        Shared.checkRawType(info.rawType, MYSQL_RULES), info.nullable and "NULL" or "NOT NULL",
    }
    if info.default ~= nil then
        local default = info.defaultIsExpression and Shared.checkRawType(info.default, MYSQL_RULES) or self:quoteLiteral(info.default)
        parts[#parts + 1] = "DEFAULT " .. default
    elseif info.nullable and not info.autoIncrement then
        parts[#parts + 1] = "DEFAULT NULL"
    end
    if info.autoIncrement then parts[#parts + 1] = "AUTO_INCREMENT" end
    if info.onUpdateCurrentTimestamp then parts[#parts + 1] = "ON UPDATE CURRENT_TIMESTAMP" end
    return table.concat(parts, " ")
end

---@param tableName string
---@param ifExists? boolean
---@return string
function Schema:dropTable(tableName, ifExists)
    return (ifExists and "DROP TABLE IF EXISTS " or "DROP TABLE ") .. self:quoteId(tableName)
end

-- ─── Introspection ────────────────────────────────────────────────

local LOGICAL_TYPES = {
    tinyint = "integer", smallint = "integer", mediumint = "integer", int = "integer", integer = "integer",
    bigint = "bigInteger", varchar = "string", char = "string", text = "text", tinytext = "text",
    mediumtext = "text", longtext = "text", json = "json", float = "float", double = "double",
    real = "double", decimal = "decimal", numeric = "decimal", date = "date", datetime = "datetime",
    timestamp = "timestamp", enum = "enum", set = "set", blob = "binary", tinyblob = "binary",
    mediumblob = "binary", longblob = "binary", binary = "binary", varbinary = "binary",
}

---@param row table
---@return string
local function logicalType(row)
    local rawType = tostring(row.column_type or ""):lower()
    if rawType == "tinyint(1)" or rawType == "bit(1)" then return "boolean" end
    local base = tostring(row.data_type or rawType:match("^%a+") or ""):lower()
    return LOGICAL_TYPES[base] or base
end

--- Default as stored by information_schema: MariaDB quotes literals and writes NULL,
--- MySQL 8 flags expressions with DEFAULT_GENERATED.
---@param row table
---@return string|nil default
---@return boolean isExpression
local function readDefault(row)
    local raw = row.column_default
    if raw == nil or raw == "NULL" then return nil, false end
    raw = tostring(raw)
    if raw:match("^'.*'$") then return SqlLexer.stringList(raw, MYSQL_RULES)[1], false end
    local extra = tostring(row.extra or ""):upper()
    if extra:find("DEFAULT_GENERATED", 1, true) then return raw, true end
    if raw:match("^[%a_]+%(.*%)$") or raw:upper() == "CURRENT_TIMESTAMP" then return raw, true end
    return raw, false
end

---@param row table
---@return OrvexColumnInfo
local function readColumn(row)
    local extra = tostring(row.extra or ""):lower()
    local default, isExpression = readDefault(row)
    local info = {
        name = row.column_name, rawType = row.column_type, type = logicalType(row),
        nullable = Shared.yes(row.is_nullable), default = default, defaultIsExpression = isExpression,
        primary = row.column_key == "PRI", autoIncrement = extra:find("auto_increment", 1, true) ~= nil,
        onUpdateCurrentTimestamp = extra:find("on update current_timestamp", 1, true) ~= nil,
    }
    if info.type == "enum" or info.type == "set" then info.enumValues = SqlLexer.stringList(row.column_type, MYSQL_RULES) end
    return info
end

---@return string sql
---@return any[] params
---@return fun(rows: table[]): string[] read
function Schema:listTablesQuery()
    return "SELECT TABLE_NAME AS table_name FROM information_schema.TABLES WHERE TABLE_SCHEMA = DATABASE() "
        .. "AND TABLE_TYPE = 'BASE TABLE' ORDER BY TABLE_NAME", {}, function(rows)
        local names = {}
        for i, row in ipairs(rows) do names[i] = row.table_name end
        return names
    end
end

--- Columns of a table, the table name bound (never spliced into the SQL).
---@param tableName string
---@return string sql
---@return any[] params
---@return fun(rows: table[]): OrvexColumnInfo[] read
function Schema:columnsQuery(tableName)
    return "SELECT COLUMN_NAME AS column_name, COLUMN_TYPE AS column_type, DATA_TYPE AS data_type, "
        .. "IS_NULLABLE AS is_nullable, COLUMN_DEFAULT AS column_default, COLUMN_KEY AS column_key, EXTRA AS extra "
        .. "FROM information_schema.COLUMNS WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = ? ORDER BY ORDINAL_POSITION",
        { tableName }, function(rows)
            local columns = {}
            for i, row in ipairs(rows) do columns[i] = readColumn(row) end
            return columns
        end
end

---@param tableName string
---@param column string
---@return string sql
---@return any[] params
function Schema:columnExistsQuery(tableName, column)
    return "SELECT COLUMN_NAME AS column_name FROM information_schema.COLUMNS WHERE TABLE_SCHEMA = DATABASE() "
        .. "AND TABLE_NAME = ? AND COLUMN_NAME = ?", { tableName, column }
end

-- ─── Migration tracking ───────────────────────────────────────────

Schema.TRACKING = {
    createTableSQL = [[CREATE TABLE IF NOT EXISTS `orvex_migrations` (
  `id` INT UNSIGNED NOT NULL AUTO_INCREMENT,
  `name` VARCHAR(255) NOT NULL,
  `resource` VARCHAR(255) NOT NULL DEFAULT '',
  `batch` INT NOT NULL DEFAULT 1,
  `executed_at` TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (`id`),
  UNIQUE KEY `name` (`name`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4]],
    resourceColumnExistsSQL = "SELECT COLUMN_NAME FROM information_schema.COLUMNS "
        .. "WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = 'orvex_migrations' AND COLUMN_NAME = 'resource'",
    addResourceColumnSQL = "ALTER TABLE `orvex_migrations` ADD COLUMN `resource` VARCHAR(255) NOT NULL DEFAULT '' AFTER `name`",
    recordSQL = "INSERT INTO orvex_migrations (name, batch, resource) VALUES (?, ?, ?)",
    unrecordSQL = "DELETE FROM orvex_migrations WHERE name = ? AND resource = ?",
    setBatchSQL = "UPDATE orvex_migrations SET batch = ? WHERE name = ? AND resource = ? AND batch = ?",
    readRecordsSQL = "SELECT id, name, batch, resource FROM orvex_migrations ORDER BY id",
}

OrvexDialectMySQLSchema = Schema
return Schema
