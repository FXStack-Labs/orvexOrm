-- tests/test_index_names.lua
-- Default index names on PostgreSQL, where they are global to the schema: a name another
-- table (or another column list) already has would make CREATE INDEX IF NOT EXISTS skip the
-- index without a word. The migration runner and Model.sync read the owner of each name.
-- Run: sh scripts/lua-tests.sh tests/test_index_names.lua

package.path = "./?/init.lua;./?.lua;" .. package.path

require("tests.support.fivem_mock")
local T = require("tests.support.harness")
local Adapter = require("database.adapter")
local Migration = require("core.migration")
local Step = require("core.migration.step")

--- PostgreSQL adapter over a list of existing relations, by name: `{ table, columns, unique }`
--- for an index (columns as pg_get_indexdef writes them), `{}` for anything else.
local function database(relations)
    local driver = { log = {}, reads = 0 }
    function driver.run(_, sql, params)
        if sql:find("pg_get_indexdef", 1, true) then
            driver.reads = driver.reads + 1
            local found = relations[params[1]]
            if not found then return { rows = {} } end
            return { rows = { { table_name = found[1], columns = found[2], is_unique = found[3] == true } } }
        end
        if sql:find("information_schema.columns c", 1, true) then
            return { rows = { { column_name = "b", data_type = "integer", is_nullable = "YES" },
                { column_name = "c", data_type = "integer", is_nullable = "YES" },
                { column_name = "b_c", data_type = "integer", is_nullable = "YES" } } }
        end
        driver.log[#driver.log + 1] = sql
        return { rows = {}, affectedRows = 0 }
    end
    function driver.scalar() error("scalar() is not used with a full-result driver", 0) end
    function driver.execute(self, sql, params) return self:run(sql, params).rows end
    return driver, Adapter.new(driver, { dialect = "postgres" })
end

---@param relations table
---@param up fun(schema: OrvexSchemaBuilder)
---@return string[] names of the indexes the step creates
local function indexNames(relations, up)
    local _, adapter = database(relations)
    local names = {}
    for _, sql in ipairs(Step.build(up, adapter)) do
        names[#names + 1] = sql:match('INDEX IF NOT EXISTS "([^"]+)"')
    end
    return names
end

T.section("migrations")

local function uniqueC(schema) schema:table("a_b", function(t) t:unique("c") end) end

T.eq(indexNames({}, uniqueC)[1], "a_b_c_key", "a free name is the usual one")
T.eq(indexNames({ a_b_c_key = { "a_b", "c", true } }, uniqueC)[1], "a_b_c_key", "so is the name of the same index")

local renamed = indexNames({ a_b_c_key = { "a", "b_c", true } }, uniqueC)[1]
T.match(renamed, "^a_b_c_%x%x%x%x%x%x%x%x_key$", "a name another table has gets a suffix")
T.eq(indexNames({ a_b_c_key = { "a", "b_c", true }, [renamed] = { "a_b", "c", true } }, uniqueC)[1], renamed,
    "the suffix is the same on every run")
T.match(indexNames({ a_b_c_key = {} }, uniqueC)[1], "_%x+_key$", "a table or a sequence takes a name as well")
T.match(indexNames({ a_b_c_key = { "a_b", "c", false } }, uniqueC)[1], "_%x+_key$",
    "an index that is not unique does not stand for a unique one")
T.eq(indexNames({ a_b_c_key = { "a_b", "lower((c)::text)", true } }, uniqueC)[1], "a_b_c_key",
    "a unique index on the same column is left alone, LOWER() or not")
T.eq(indexNames({ a_b_c_key = { "a_b", "(c + 1)", true } }, uniqueC)[1], "a_b_c_key",
    "an index that cannot be read is taken as the same one")

T.match(indexNames({ a_b_c_idx = { "a", "b_c" } }, function(schema)
    schema:table("a", function(t) t:index({ "b", "c" }) end)
end)[1], "_%x+_idx$", "two column lists of one table can spell the same name")

local both = indexNames({}, function(schema)
    schema:create("a", function(t) t:integer("b_c"); t:index("b_c") end)
    schema:create("a_b", function(t) t:integer("c"); t:index("c") end)
end)
T.eq(both[1], "a_b_c_idx", "two tables of one step: the first keeps the name")
T.match(both[2], "_%x+_idx$", "and the second gets another one")

T.eq(indexNames({ a_b_c_key = { "a", "b_c", true } }, function(schema)
    schema:drop("a")
    uniqueC(schema)
end)[1], "a_b_c_key", "dropping the table of an index frees its name")

local fkName = indexNames({ a_b_fk_idx = { "z", "b" } }, function(schema)
    schema:table("a", function(t) t:foreignKey("b", "z", "id") end)
end)[1]
T.match(fkName, "^a_b_%x+_fk_idx$", "the index of a foreign key follows the same rule")

T.raises(function()
    indexNames({ mine = { "other", "c" } }, function(schema)
        schema:table("a_b", function(t) t:index("c", "mine") end)
    end)
end, "a name given by hand and already used is refused", "'mine'")

T.section("Model.sync")

local driver, adapter = database({ a_b_c_key = { "a", "b_c", true } })
Migration.sync("a_b", { id = "number", c = { type = "string", unique = true } }, "id", adapter)
T.match(driver.log[2], 'CREATE UNIQUE INDEX IF NOT EXISTS "a_b_c_%x+_key" ON "a_b" %(LOWER%("c"%)%)',
    "the unique index of a model is created under another name")

driver, adapter = database({})
Migration.sync("a_b", { id = "number", c = "string" }, "id", adapter)
T.eq(driver.reads, 0, "a model without an index reads nothing")

T.finish()
