-- tests/test_two_databases.lua
-- Relations between models of two databases (two adapters): every statement goes to the
-- database of the table it touches, and a createWith that would need one transaction on two
-- databases is refused before any write.
-- Run: sh scripts/lua-tests.sh tests/test_two_databases.lua

package.path = "./?/init.lua;./?.lua;" .. package.path

require("tests.support.fivem_mock")
local T = require("tests.support.harness")
local ORM = require("core.orm")
local Adapter = require("database.adapter")

--- An adapter on its own driver double, whose log holds every statement, batches included.
---@param dialect? string
---@param answer? fun(sql: string): any
local function newDatabase(dialect, answer)
    local driver = { log = {} }
    local function call(_, sql)
        driver.log[#driver.log + 1] = sql
        local given = answer and answer(sql)
        if given ~= nil then return given end
        return sql:match("^SELECT") and {} or 7
    end
    driver.execute, driver.scalar = call, call
    function driver.transaction(_, queries)
        for _, q in ipairs(queries) do driver.log[#driver.log + 1] = q.query end
        return true
    end
    return driver, Adapter.new(driver, { dialect = dialect })
end

local game, gameAdapter = newDatabase(nil, function(sql)
    if sql:match("^SELECT") then return { { id = 1, name = "a" } } end
end)
local logs, logsAdapter = newDatabase("postgres", function(sql)
    if sql:match("COUNT") then return { { fk = 1, cnt = 3 } } end
end)

local Player = ORM.model("td_players", { id = "number", name = "string" }, { adapter = gameAdapter })
local Entry = ORM.model("td_entries", { id = "number", player_id = "number", text = "string" }, { adapter = logsAdapter })
local Tag = ORM.model("td_tags", { id = "number", label = "string" }, { adapter = logsAdapter })
local Item = ORM.model("td_items", { id = "number", player_id = "number", label = "string" }, { adapter = gameAdapter })
Player.hasMany("entries", Entry, { foreignKey = "player_id" })
Player.hasMany("items", Item, { foreignKey = "player_id" })
Player.belongsToMany("tags", Tag, { pivot = "td_player_tags", foreignKey = "player_id", otherKey = "tag_id" })

local function reset()
    for _, driver in ipairs({ game, logs }) do
        for i = #driver.log, 1, -1 do driver.log[i] = nil end
    end
    ORM.flushCache()
end

T.section("countByRelation counts in the database of the related model")

reset()
local counts = Player.countByRelation("entries")
T.eq(#game.log, 1, "the parents are read from their database")
T.match(logs.log[1], '^SELECT "td_entries"', "the count runs in the related database, in its dialect")
T.eq(counts[1] and counts[1].count, 3, "the count is read back")

T.section("createWith writes the nested rows in the database of their model")

reset()
Player.createWith({ name = "a", entries = { { text = "x" } } })
T.eq(#game.log, 1, "only the parent is written in its database")
T.match(logs.log[1], '^INSERT INTO "td_entries"', "the child row goes to the related database, in its dialect")

reset()
Player.createWith({ name = "a", tags = { { label = "x" } } })
T.eq(#game.log, 1, "belongsToMany: only the parent is written in its database")
T.match(logs.log[2], '^INSERT INTO "td_player_tags"', "the pivot row is next to the related row, as attach writes it")

T.section("createWith refuses nested rows of two databases")

reset()
local err = T.errorOf(function()
    Player.createWith({ name = "a", entries = { { text = "x" } }, items = { { label = "y" } } })
end)
T.match(err, "two databases", "the error names the reason")
T.eq(#game.log + #logs.log, 0, "nothing is written")

reset()
Player.createWith({ name = "a", entries = {}, items = { { label = "y" } } })
T.eq(#logs.log, 0, "an empty list needs no transaction in its database")
T.eq(#game.log, 2, "the parent and its item are written")

T.finish()
