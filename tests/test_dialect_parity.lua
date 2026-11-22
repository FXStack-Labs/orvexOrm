-- tests/test_dialect_parity.lua
-- The builders declare the columns the 1.x DDL had (plan J6, J8): every column TableBuilder
-- (schema:create) and core/migration/columns.lua (Model.sync) declare is compared, in MySQL,
-- with the OrvexColumnSpec it stands for. The 1.x SQL itself is pinned by the capture
-- baseline (tests/tools/sql_baseline.txt), which changed in J8 only where noted below.
-- Run: docker run --rm -v "$(pwd)":/app -w /app nickblah/lua:5.4 lua tests/test_dialect_parity.lua

package.path = "./?/init.lua;./?.lua;" .. package.path

local T = require("tests.support.harness")
local Dialect = require("database.dialect")
local TableBuilder = require("core.migration.table_builder")
local Columns = require("core.migration.columns")

local MySQL = Dialect.get("mysql")

--- MySQL SQL of the one column a TableBuilder call declares.
---@param declare fun(t: OrvexTableBuilder)
---@return string
local function builderColumn(declare)
    local t = TableBuilder.new()
    declare(t)
    return MySQL:columnDefinition(t._columns[1])
end

-- ─── schema:create / schema:table (TableBuilder) ───

T.section("TableBuilder -> MySQL:columnDefinition")

local BUILDER = {
    { "string", function(t) t:string("name") end, { name = "name", type = "string" } },
    { "string(60)", function(t) t:string("name", 60) end, { name = "name", type = "string", length = 60 } },
    { "integer", function(t) t:integer("n") end, { name = "n", type = "integer" } },
    { "integer unsigned", function(t) t:integer("n", { unsigned = true }) end, { name = "n", type = "integer", unsigned = true } },
    { "bigInteger", function(t) t:bigInteger("n") end, { name = "n", type = "bigInteger" } },
    { "bigInteger unsigned", function(t) t:bigInteger("n", { unsigned = true }) end,
        { name = "n", type = "bigInteger", unsigned = true } },
    { "boolean", function(t) t:boolean("b") end, { name = "b", type = "boolean", default = false } },
    { "text", function(t) t:text("t") end, { name = "t", type = "text" } },
    { "json", function(t) t:json("j") end, { name = "j", type = "json" } },
    { "float", function(t) t:float("f") end, { name = "f", type = "float" } },
    { "double", function(t) t:double("d") end, { name = "d", type = "double" } },
    { "date", function(t) t:date("d") end, { name = "d", type = "date" } },
    { "datetime", function(t) t:datetime("d") end, { name = "d", type = "datetime" } },
    { "timestamp", function(t) t:timestamp("ts") end,
        { name = "ts", type = "timestamp", default = { expression = "CURRENT_TIMESTAMP" } } },
    { "id", function(t) t:id() end, { name = "id", type = "increments" } },
    { "primaryString", function(t) t:primaryString("identifier") end,
        { name = "identifier", type = "string", length = 60, primary = true } },
    { "enum", function(t) t:enum("k", { "a", "b'c" }) end, { name = "k", type = "enum", enumValues = { "a", "b'c" } } },
    { "softDeletes", function(t) t:softDeletes() end, { name = "deleted_at", type = "datetime" } },
}
for _, case in ipairs(BUILDER) do
    local label, declare, spec = case[1], case[2], case[3]
    T.eq(MySQL:columnDefinition(spec), builderColumn(declare), "TableBuilder:" .. label)
end

-- ─── Model.sync (core/migration/columns.lua) ───

T.section("Model.sync columns -> MySQL:columnDefinition")

--- J8 decision (plan J8, first bullet): a nullable JSON / TEXT column of Model.sync now has
--- no `DEFAULT NULL`, like TableBuilder:json() / :text() (1.x wrote `NULL DEFAULT NULL`).
--- Both forms are valid on MySQL 8 and MariaDB 10.4; one form for both builders.
local DECIDED = {
    json = "`v` JSON NULL",
    auto = "`v` TEXT NULL",
}

local MODEL = {
    { "string", "string", { name = "v", type = "string" } },
    { "number", "number", { name = "v", type = "integer" } },
    { "float (DOUBLE)", "float", { name = "v", type = "double" } },
    { "boolean", "boolean", { name = "v", type = "boolean" } },
    { "json", "json", { name = "v", type = "json" } },
    { "auto", "auto", { name = "v", type = "text" } },
    { "date", "date", { name = "v", type = "date" } },
    { "datetime", "datetime", { name = "v", type = "datetime" } },
    { "timestamp", "timestamp", { name = "v", type = "timestamp" } },
    { "string definition", { type = "string", length = 60, unique = true },
        { name = "v", type = "string", length = 60, unique = true } },
    { "unsigned number definition", { type = "number", unsigned = true }, { name = "v", type = "integer", unsigned = true } },
    { "json with a default", { type = "json", default = "{}" }, { name = "v", type = "json", default = "{}" } },
    { "number not null with a default", { type = "number", nullable = false, default = 1 },
        { name = "v", type = "integer", nullable = false, default = 1 } },
}
for _, case in ipairs(MODEL) do
    local label, def, spec = case[1], case[2], case[3]
    local written = Columns.columnToSQL("v", def, false)
    T.eq(written, MySQL:columnDefinition(spec), "Model.sync " .. label)
    local decided = type(def) == "string" and DECIDED[def] or nil
    if decided then T.eq(written, decided, ("Model.sync %s: J8 form without DEFAULT NULL"):format(label)) end
end

T.eq(MySQL:columnDefinition({ name = "id", type = "integer", nullable = false, autoIncrement = true, primary = true }),
    Columns.columnToSQL("id", "number", true), "Model.sync number primary key: INT NOT NULL AUTO_INCREMENT")

T.finish()
