-- core/migration/columns.lua
-- Column definitions of Model.sync(): field types, DEFAULT literals,
-- VARCHAR lengths and the CREATE TABLE of a model.

local Helpers = OrvexHelpers or require("utils.helpers")
local assertId = Helpers.assertSafeIdentifier
local ensure   = Helpers.ensure

---@alias OrvexColumnDef { type: string, length?: number, nullable?: boolean, default?: any, primary?: boolean, unique?: boolean, autoIncrement?: boolean, unsigned?: boolean, references?: { table: string, column: string } }

--- `exact_string` compares with its case: a binary collation (MySQL 8 and MariaDB).
local BINARY_COLLATION = " CHARACTER SET utf8mb4 COLLATE utf8mb4_bin"

---@type table<string, string>
local TYPE_MAP = {
    string    = "VARCHAR(255)",
    exact_string = "VARCHAR(255)" .. BINARY_COLLATION,
    number    = "INT",
    float     = "DOUBLE",
    boolean   = "TINYINT(1)",
    json      = "JSON",
    auto      = "TEXT",
    date      = "DATE",
    datetime  = "DATETIME",
    timestamp = "TIMESTAMP",
}

--- Column types MySQL only lets default to an expression: `DEFAULT ('x')`
--- (MySQL 8.0.13+, MariaDB 10.2+); a plain literal is refused (ERROR 1101).
local EXPRESSION_DEFAULT_TYPES = { TEXT = true, JSON = true }

--- VARCHAR length accepted by MySQL.
local MAX_VARCHAR_LENGTH = 65535
local VARCHAR_LENGTH_MESSAGE = "VARCHAR length must be an integer between 1 and 65535"

---@param length any
---@return boolean
local function isVarcharLength(length)
    return type(length) == "number" and length % 1 == 0 and length >= 1 and length <= MAX_VARCHAR_LENGTH
end

--- SQL literal of a declared default. Only strings, booleans and finite
--- numbers are accepted: anything else (a table with __tostring, NaN, ...)
--- would be spliced into the DDL verbatim.
---@param columnName string
---@param default any
---@return string
local function defaultLiteral(columnName, default)
    if type(default) == "string" then
        return Helpers.quoteLiteral(default)
    elseif type(default) == "boolean" then
        return default and "1" or "0"
    elseif Helpers.isFiniteNumber(default) then
        return tostring(default)
    end
    error(("[OrvexORM] Invalid DEFAULT for column '%s': expected a string, a boolean or a finite number, got %s"):format(
        columnName, type(default) == "number" and tostring(default) or type(default)
    ), 0)
end

-- ─── Column spec ────────────────────────────────────────────────────

---@class OrvexColumnSqlParts
---@field colType string
---@field nullable? boolean
---@field default? any
---@field unique? boolean
---@field autoIncrement? boolean
---@field unsigned? boolean

---@param name string
---@param def OrvexColumnDef
---@return string
local function tableDefType(name, def)
    if def.length and (def.type == "string" or def.type == "exact_string") then
        ensure(isVarcharLength(def.length), ("column '%s': %s"):format(name, VARCHAR_LENGTH_MESSAGE))
        return ("VARCHAR(%d)"):format(def.length) .. (def.type == "exact_string" and BINARY_COLLATION or "")
    end
    return TYPE_MAP[def.type] or "TEXT"
end

---@param name string
---@param def OrvexColumnDef
---@param isPrimaryKey? boolean
---@return OrvexColumnSqlParts
local function tableDefSpec(name, def, isPrimaryKey)
    local nullable = def.nullable
    if nullable == nil then nullable = not (isPrimaryKey or def.primary) end
    return {
        colType       = tableDefType(name, def),
        nullable      = nullable,
        default       = def.default,
        unique        = def.unique,
        autoIncrement = def.autoIncrement,
        unsigned      = def.unsigned,
    }
end

---@param name string
---@param def any
---@param isPrimaryKey? boolean
---@return OrvexColumnSqlParts
local function columnSpec(name, def, isPrimaryKey)
    if type(def) == "string" then
        return {
            colType       = TYPE_MAP[def] or "TEXT",
            nullable      = not isPrimaryKey,
            autoIncrement = isPrimaryKey and (def == "number"),
        }
    elseif type(def) == "table" then
        return tableDefSpec(name, def, isPrimaryKey)
    end
    return { colType = "TEXT", nullable = true }
end

---@param name string
---@param spec OrvexColumnSqlParts
---@return string|nil clause the DEFAULT clause, if any
local function defaultClause(name, spec)
    if spec.default ~= nil then
        local literal = defaultLiteral(name, spec.default)
        if EXPRESSION_DEFAULT_TYPES[spec.colType] then literal = "(" .. literal .. ")" end
        return "DEFAULT " .. literal
    elseif spec.nullable and not spec.autoIncrement then
        return "DEFAULT NULL"
    end
    return nil
end

---@param name string
---@param def string|OrvexColumnDef
---@param isPrimaryKey? boolean
---@return string sql
local function columnToSQL(name, def, isPrimaryKey)
    assertId(name)
    local spec = columnSpec(name, def, isPrimaryKey)
    local parts = { ("`%s`"):format(name), spec.colType }
    local function add(clause) parts[#parts + 1] = clause end

    if spec.unsigned then add("UNSIGNED") end
    add(spec.nullable and "NULL" or "NOT NULL")
    if spec.autoIncrement then add("AUTO_INCREMENT") end
    local default = defaultClause(name, spec)
    if default then add(default) end
    if spec.unique and not isPrimaryKey then add("UNIQUE") end

    return table.concat(parts, " ")
end

-- ─── Model.sync() table ─────────────────────────────────────────────

--- Same column as TableBuilder:id(), used when a model does not declare its primary key.
---@param primaryKey string
---@return string sql
local function autoIncrementPrimaryKeySQL(primaryKey)
    return ("`%s` INT UNSIGNED NOT NULL AUTO_INCREMENT"):format(primaryKey)
end

--- Builds the CREATE TABLE used by Model.sync(). When `primaryKey` is not
--- declared in `fields`, an `INT UNSIGNED NOT NULL AUTO_INCREMENT` column is
--- injected first, like TableBuilder:id().
---@param tableName string
---@param fields table<string, OrvexFieldType|OrvexColumnDef>
---@param primaryKey string
---@return string sql
local function generateCreateSQL(tableName, fields, primaryKey)
    assertId(tableName)
    assertId(primaryKey)
    local colParts = {}

    if fields[primaryKey] == nil then
        colParts[1] = "  " .. autoIncrementPrimaryKeySQL(primaryKey)
    end
    for _, name in ipairs(Helpers.sortedKeys(fields)) do
        colParts[#colParts + 1] = "  " .. columnToSQL(name, fields[name], name == primaryKey)
    end
    colParts[#colParts + 1] = ("  PRIMARY KEY (`%s`)"):format(primaryKey)

    return ("CREATE TABLE IF NOT EXISTS `%s` (\n%s\n) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4"):format(
        tableName, table.concat(colParts, ",\n")
    )
end

---@class OrvexMigrationColumnsModule
local Columns = {
    TYPE_MAP               = TYPE_MAP,
    VARCHAR_LENGTH_MESSAGE = VARCHAR_LENGTH_MESSAGE,
    isVarcharLength        = isVarcharLength,
    columnToSQL            = columnToSQL,
    generateCreateSQL      = generateCreateSQL,
}

OrvexMigrationColumns = Columns
return Columns
