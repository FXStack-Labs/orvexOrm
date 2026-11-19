-- core/migration/schema_builder.lua
-- SchemaBuilder: the statements of a migration's up/down, rendered as
-- CREATE TABLE, ALTER TABLE and DROP TABLE. Column definitions live in
-- core/migration/columns.lua, the table declarations in
-- core/migration/table_builder.lua; both are re-exported here.

local Helpers      = OrvexHelpers or require("utils.helpers")
local Columns      = OrvexMigrationColumns or require("core.migration.columns")
local TableBuilder = OrvexMigrationTableBuilder or require("core.migration.table_builder")
local assertId = Helpers.assertSafeIdentifier
local ensure   = Helpers.ensure

---@class OrvexSchemaBuilder
---@field private _statements string[] SQL statements, in call order
local SchemaBuilder = {}
SchemaBuilder.__index = SchemaBuilder

-- ─── SQL fragments shared by CREATE TABLE and ALTER TABLE ───────────

---@param columns string[]
---@return string
local function quoteColumnList(columns)
    local quoted = {}
    for _, c in ipairs(columns) do quoted[#quoted + 1] = "`" .. c .. "`" end
    return table.concat(quoted, ", ")
end

---@param tableName string
---@param fk table
---@return string
local function foreignKeyClause(tableName, fk)
    return ("CONSTRAINT `%s` FOREIGN KEY (`%s`) REFERENCES `%s` (`%s`) ON DELETE %s ON UPDATE %s"):format(
        ("fk_%s_%s"):format(tableName, fk.column), fk.column, fk.refTable, fk.refColumn, fk.onDelete, fk.onUpdate
    )
end

---@param tableName string
---@param tb OrvexTableBuilder
---@return string sql
local function buildCreateTableSQL(tableName, tb)
    local colParts = {}
    local pkName = nil
    for _, col in ipairs(tb._columns) do
        colParts[#colParts + 1] = "  " .. col.sql
        if col.primary then
            ensure(pkName == nil, ("[OrvexORM] create('%s'): only one primary column is supported, got '%s' and '%s'")
                :format(tableName, tostring(pkName), col.name))
            pkName = col.name
        end
    end
    if pkName then
        colParts[#colParts + 1] = ("  PRIMARY KEY (`%s`)"):format(pkName)
    end
    for _, idx in ipairs(tb._indexes) do
        local keyword = idx.unique and "UNIQUE KEY" or "KEY"
        colParts[#colParts + 1] = ("  %s `%s` (%s)"):format(keyword, idx.name, quoteColumnList(idx.columns))
    end
    for _, fk in ipairs(tb._foreignKeys) do
        colParts[#colParts + 1] = "  " .. foreignKeyClause(tableName, fk)
    end
    return ("CREATE TABLE IF NOT EXISTS `%s` (\n%s\n) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4"):format(
        tableName, table.concat(colParts, ",\n")
    )
end

--- ALTER TABLE statements for one table() call. Columns are added, dropped
--- and renamed first so that indexes and foreign keys can target them.
---@param tableName string
---@param tb OrvexTableBuilder
---@return string[] statements
local function buildAlterTableSQL(tableName, tb)
    local alter = ("ALTER TABLE `%s` "):format(tableName)
    local statements = {}
    local function add(clause) statements[#statements + 1] = alter .. clause end

    for _, col in ipairs(tb._columns) do
        add("ADD COLUMN " .. col.sql .. (col.primary and " PRIMARY KEY" or ""))
    end
    for _, colName in ipairs(tb._dropColumns) do
        add(("DROP COLUMN `%s`"):format(colName))
    end
    for _, r in ipairs(tb._renames) do
        add(("RENAME COLUMN `%s` TO `%s`"):format(r.from, r.to))
    end
    for _, idx in ipairs(tb._indexes) do
        local keyword = idx.unique and "ADD UNIQUE INDEX" or "ADD INDEX"
        add(("%s `%s` (%s)"):format(keyword, idx.name, quoteColumnList(idx.columns)))
    end
    for _, fk in ipairs(tb._foreignKeys) do
        add("ADD " .. foreignKeyClause(tableName, fk))
    end
    return statements
end

-- ─── SchemaBuilder methods ──────────────────────────────────────────
-- Every operation appends its SQL to `_statements` when it is called,
-- so toSQL() returns the statements in call order.

function SchemaBuilder.new()
    return setmetatable({ _statements = {} }, SchemaBuilder)
end

---@param sql string
function SchemaBuilder:_push(sql)
    self._statements[#self._statements + 1] = sql
end

---@param callback fun(table: OrvexTableBuilder)
---@return OrvexTableBuilder
local function buildTable(callback)
    local tb = TableBuilder.new()
    callback(tb)
    return tb
end

---@param tableName string
---@param callback fun(table: OrvexTableBuilder)
function SchemaBuilder:create(tableName, callback)
    assertId(tableName)
    self:_push(buildCreateTableSQL(tableName, buildTable(callback)))
end

---@param tableName string
function SchemaBuilder:drop(tableName)
    assertId(tableName)
    self:_push(("DROP TABLE `%s`"):format(tableName))
end

---@param tableName string
function SchemaBuilder:dropIfExists(tableName)
    assertId(tableName)
    self:_push(("DROP TABLE IF EXISTS `%s`"):format(tableName))
end

---@param tableName string
---@param callback fun(table: OrvexTableBuilder)
function SchemaBuilder:table(tableName, callback)
    assertId(tableName)
    for _, sql in ipairs(buildAlterTableSQL(tableName, buildTable(callback))) do
        self:_push(sql)
    end
end

---@param sql string
function SchemaBuilder:raw(sql)
    self:_push(sql)
end

---@return string[]
function SchemaBuilder:toSQL()
    return table.move(self._statements, 1, #self._statements, 1, {})
end

---@class OrvexMigrationSchemaModule
local Schema = {
    TYPE_MAP          = Columns.TYPE_MAP,
    columnToSQL       = Columns.columnToSQL,
    generateCreateSQL = Columns.generateCreateSQL,
    SchemaBuilder     = SchemaBuilder,
    TableBuilder      = TableBuilder,
}

OrvexMigrationSchema = Schema
return Schema
