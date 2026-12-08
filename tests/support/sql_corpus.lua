-- tests/support/sql_corpus.lua
-- SQL corpus of the Lua suites (plan 2.0 §6.3). Loaded before a suite through LUA_INIT_5_4
-- when ORVEX_SQL_CORPUS names a file: every statement an OrvexAdapter sends (run, execute,
-- scalar, transaction) is appended to it as one JSON line
--   {"suite":"tests/test_x.lua","dialect":"postgres","sql":"...","params":[...]}
-- and every model the suite declares as one line too, so the replay can build its tables
-- with the declared column types (PostgreSQL types the parameters from the columns):
--   {"suite":"tests/test_x.lua","model":"players","primaryKey":"id","fields":{"name":"string"}}
-- driver/tests/integration/corpus.test.ts replays the lines on the real servers of their
-- dialect. With ORVEX_SQL_CORPUS_DIALECT=postgres, every adapter created without an
-- explicit dialect speaks PostgreSQL: the MySQL suites then emit the PostgreSQL SQL of the
-- same scenarios (their assertions, written for MySQL, fail; only the SQL is kept).
-- Run every suite with tests/tools/sql_corpus.lua rather than by hand.

local corpusPath = os.getenv("ORVEX_SQL_CORPUS")
if not corpusPath then return end

local Json = require("tests.support.json")

local out = assert(io.open(corpusPath, "a"))
out:setvbuf("no")
local suite = os.getenv("ORVEX_SQL_CORPUS_SUITE") or "?"
local forcedDialect = os.getenv("ORVEX_SQL_CORPUS_DIALECT")

local MAX_SAFE_INTEGER = 9007199254740991
local BINARY_KEY = "__orvex_b64"

--- A param as the bridge sends it: NULL markers and holes are null, binary markers stay
--- tagged, integers past 2^53 become strings (database/driver.lua).
---@param value any
---@return string
local function encodeParam(value)
    local kind = type(value)
    if kind == "number" then
        if math.type(value) == "integer" and (value > MAX_SAFE_INTEGER or value < -MAX_SAFE_INTEGER) then
            return Json.encode(tostring(value))
        end
        return Json.encode(value)
    end
    if kind == "string" or kind == "boolean" then return Json.encode(value) end
    if kind == "table" and type(value[BINARY_KEY]) == "string" then
        return '{"' .. BINARY_KEY .. '":' .. Json.encode(value[BINARY_KEY]) .. "}"
    end
    return "null"
end

---@param params any
---@return string|nil nil when a param is not bindable (the statement is skipped)
local function encodeParams(params)
    if type(params) ~= "table" then return "[]" end
    local n = 0
    for key in pairs(params) do
        if math.type(key) ~= "integer" then return nil end
        if key > n then n = key end
    end
    local parts = {}
    for i = 1, n do parts[i] = encodeParam(params[i]) end
    return "[" .. table.concat(parts, ",") .. "]"
end

--- SQL produced by the ORM itself (core/query.lua statements, builder SQL): only those
--- statements are recorded. Raw SQL a suite writes by hand (`ORM.raw`, `tx:addRaw`, fake
--- statements sent to doubles) is not the core's output. The DDL of migrations (migrate and
--- rollback) is replayed apart, in order, by driver/tests/integration/migration.test.ts
--- (tests/golden/migration.json); the DDL of Model.sync (tests/golden/ddl.json) is not replayed
--- on a server, it goes through the same dialect:createTable as SchemaBuilder:create.
local generated = {}

--- Hand-written fragments a suite passes to the builder (whereRaw, whereInSub, whereExists,
--- having): a statement holding one is the suite's SQL as much as the core's (a MySQL
--- JSON_EXTRACT, say), so it is not recorded either.
local rawFragments = {}

---@param statement string
---@return boolean
local function holdsRawFragment(statement)
    for fragment in pairs(rawFragments) do
        if statement:find(fragment, 1, true) then return true end
    end
    return false
end

---@param sql any
---@param dialectName string dialect that produced it
local function remember(sql, dialectName)
    if type(sql) == "string" then generated[sql] = dialectName end
end

---@param dialect any
---@param sql any
---@param params any
local function record(dialect, sql, params)
    local name = type(dialect) == "table" and dialect.name or "mysql"
    -- SQL a suite built for another dialect (Query.insert is MySQL) is not this adapter's.
    if type(sql) ~= "string" or generated[sql] ~= name or holdsRawFragment(sql) then return end
    local encoded = encodeParams(params)
    if not encoded then return end
    out:write('{"suite":', Json.encode(suite), ',"dialect":', Json.encode(name), ',"sql":', Json.encode(sql),
        ',"params":', encoded, "}\n")
end

---@param primaryKey any
---@return string
local function encodePrimaryKey(primaryKey)
    if type(primaryKey) ~= "table" then return Json.encode(tostring(primaryKey or "id")) end
    local parts = {}
    for i, name in ipairs(primaryKey) do parts[i] = Json.encode(tostring(name)) end
    return "[" .. table.concat(parts, ",") .. "]"
end

--- One line per declared model: its table, primary key and declared column types
--- (managed columns included).
---@param model table
local function recordModel(model)
    if type(model) ~= "table" or type(model._tableName) ~= "string" or type(model._schema) ~= "table" then return end
    local names = {}
    for name in pairs(model._schema.allFields or {}) do names[#names + 1] = name end
    table.sort(names)
    local fields = {}
    for i, name in ipairs(names) do
        fields[i] = Json.encode(name) .. ":" .. Json.encode(tostring(model._schema.allFields[name]))
    end
    out:write('{"suite":', Json.encode(suite), ',"model":', Json.encode(model._tableName), ',"primaryKey":',
        encodePrimaryKey(model._primaryKey), ',"fields":{', table.concat(fields, ","), "}}\n")
end

---@param Factory table OrvexModelFactory
local function patchModels(Factory)
    local new = rawget(Factory, "new")
    if type(new) ~= "function" then return end
    Factory.new = function(...)
        local model = new(...)
        recordModel(model)
        return model
    end
end

---@param Adapter table
local function patch(Adapter)
    local new = rawget(Adapter, "new")
    if forcedDialect and type(new) == "function" then
        Adapter.new = function(driver, opts)
            local forced = {}
            for key, value in pairs(opts or {}) do forced[key] = value end
            if forced.dialect == nil then forced.dialect = forcedDialect end
            return new(driver, forced)
        end
    end
    for _, method in ipairs({ "run", "execute", "scalar" }) do
        local original = rawget(Adapter, method)
        if type(original) == "function" then
            Adapter[method] = function(self, sql, params, ...)
                record(self.dialect, sql, params)
                return original(self, sql, params, ...)
            end
        end
    end
    local transaction = rawget(Adapter, "transaction")
    if type(transaction) == "function" then
        Adapter.transaction = function(self, queries)
            for _, q in ipairs(queries or {}) do record(self.dialect, q.query, q.values) end
            return transaction(self, queries)
        end
    end
end

--- Wraps `owner[name]`, a producer returning a { sql } table or a SQL string first.
---@param owner table
---@param name string
---@param dialectOf fun(...): string name of the dialect producing, from the call arguments
local function watchProducer(owner, name, dialectOf)
    local original = rawget(owner, name)
    if type(original) ~= "function" then return end
    owner[name] = function(...)
        local first, second = original(...)
        remember(type(first) == "table" and first.sql or first, dialectOf(...))
        return first, second
    end
end

---@param bound table statements of core/query/statements.lua
local function watchStatements(bound)
    local dialectName = type(bound.dialect) == "table" and bound.dialect.name or "mysql"
    local function dialectOf() return dialectName end
    for name, value in pairs(bound) do
        if type(value) == "function" and name ~= "with" and name ~= "writtenTables" then
            watchProducer(bound, name, dialectOf)
        end
    end
end

--- Remembers the SQL text argument `position` of each builder method in `names`.
---@param methods table
---@param names string[]
---@param position integer
local function watchRawArguments(methods, names, position)
    for _, name in ipairs(names) do
        local original = rawget(methods, name)
        if type(original) == "function" then
            methods[name] = function(self, ...)
                local fragment = select(position, ...)
                if type(fragment) == "string" and fragment ~= "" then rawFragments[fragment] = true end
                return original(self, ...)
            end
        end
    end
end

---@param builder table
---@return string
local function builderDialect(builder)
    return type(builder) == "table" and type(builder._dialect) == "table" and builder._dialect.name or "mysql"
end

---@param Query table
local function patchQuery(Query)
    watchStatements(Query)
    local with = rawget(Query, "with")
    local seen = setmetatable({}, { __mode = "k" })
    Query.with = function(...)
        local bound = with(...)
        if not seen[bound] then
            seen[bound] = true
            watchStatements(bound)
        end
        return bound
    end
end

setmetatable(_G, {
    __newindex = function(env, key, value)
        rawset(env, key, value)
        if type(value) ~= "table" then return end
        if key == "OrvexAdapter" then patch(value) end
        if key == "OrvexQuery" then patchQuery(value) end
        if key == "OrvexModelFactory" then patchModels(value) end
        if key == "OrvexBuilderWhere" and type(value.methods) == "table" then
            watchRawArguments(value.methods, { "whereRaw", "whereExists" }, 1)
            watchRawArguments(value.methods, { "whereInSub", "whereNotInSub" }, 2)
        end
        if key == "OrvexBuilderClauses" and type(value.methods) == "table" then
            watchRawArguments(value.methods, { "having" }, 1)
        end
        if key == "OrvexBuilderSQL" and type(value.methods) == "table" then
            for _, name in ipairs({ "_buildSQL", "_buildAggregateSQL", "_buildCountSQL" }) do
                watchProducer(value.methods, name, builderDialect)
            end
        end
    end,
})
