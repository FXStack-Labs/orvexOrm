-- tests/test_audit_relations.lua
-- Audit fixes for relations: self-referencing whereHas correlation (R1),
-- eager loading / countByRelation past Builder.MAX_IN_VALUES (R4) and
-- key matching across number / numeric-string values (R7).
-- Run: lua tests/test_audit_relations.lua

package.path = "./?/init.lua;./?.lua;" .. package.path

local Mock = require("tests.support.fivem_mock")
local T = require("tests.support.harness")

local ORM = require("core.orm")
local Builder = require("core.builder")

-- ─── Models ────────────────────────────────────────────────────────

local Cat = ORM.model("categories", { id = "number", parent_id = "number", name = "string" },
    { softDelete = true })
Cat.hasMany("children", Cat, { foreignKey = "parent_id" })
Cat.hasOne("firstChild", Cat, { foreignKey = "parent_id" })
Cat.belongsTo("parent", Cat, { foreignKey = "parent_id" })

local Member = ORM.model("members", { id = "number", name = "string" })
Member.belongsToMany("friends", Member, { pivot = "friendships", foreignKey = "member_id", otherKey = "friend_id" })

local Owner = ORM.model("owners", { id = "number" })
local Car = ORM.model("cars", { id = "number", owner_id = "number" })
Owner.hasMany("cars", Car, { foreignKey = "owner_id" })
Car.belongsTo("owner", Owner, { foreignKey = "owner_id" })

local Tag = ORM.model("tags", { id = "number" })
Owner.belongsToMany("tags", Tag, { pivot = "owner_tag", foreignKey = "owner_id", otherKey = "tag_id" })

---@param sql string
---@param fragment string
---@param message string
local function contains(sql, fragment, message)
    if not T.check(sql:find(fragment, 1, true) ~= nil, message) then print("      in: " .. sql) end
end

---@param sql string
---@param fragment string
---@param message string
local function lacks(sql, fragment, message)
    if not T.check(sql:find(fragment, 1, true) == nil, message) then print("      in: " .. sql) end
end

-- ─── R1: self-referencing whereHas ─────────────────────────────────

T.section("R1 whereHas on a relation to the same table")

local sql = Cat.whereHas("children"):toSQL()
contains(sql, "EXISTS (SELECT 1 FROM `categories` AS `orvex_rel`",
    "hasMany self-relation aliases the related table in the subquery")
contains(sql, "`orvex_rel`.`parent_id` = `categories`.`id`",
    "hasMany self-relation correlates the alias with the outer row")
contains(sql, "`orvex_rel`.`deleted_at` IS NULL",
    "the soft-delete filter targets the aliased related table")

sql = Cat.whereHas("firstChild"):toSQL()
contains(sql, "`orvex_rel`.`parent_id` = `categories`.`id`", "hasOne self-relation is correlated")

sql = Cat.whereHas("parent"):toSQL()
contains(sql, "`orvex_rel`.`id` = `categories`.`parent_id`", "belongsTo self-relation is correlated")

sql = Member.whereHas("friends"):toSQL()
contains(sql, "FROM `members` AS `orvex_rel` INNER JOIN `friendships` ON `friendships`.`friend_id` = `orvex_rel`.`id`",
    "belongsToMany self-relation joins the pivot to the alias")
contains(sql, "`friendships`.`member_id` = `members`.`id`",
    "belongsToMany self-relation correlates the pivot with the outer row")
contains(sql, "SELECT 1 FROM", "belongsToMany whereHas still selects 1")

sql = Cat.whereHas("children", function(q) q:where("name", "x") end):toSQL()
contains(sql, "`name` = ?", "the callback still filters the related rows")

sql = Owner.whereHas("cars"):toSQL()
lacks(sql, "orvex_rel", "a relation to another table keeps its table name")
contains(sql, "`cars`.`owner_id` = `owners`.`id`", "a relation to another table is unchanged")

-- ─── R4: key batches ───────────────────────────────────────────────

T.section("R4 eager loading and countByRelation past MAX_IN_VALUES")

local savedMax = Builder.MAX_IN_VALUES
Builder.MAX_IN_VALUES = 2

Mock.reset()
Mock.results[1] = { { id = 1 }, { id = 2 }, { id = 3 } }
Mock.results[2] = { { id = 10, owner_id = 1 }, { id = 11, owner_id = 2 } }
Mock.results[3] = { { id = 12, owner_id = 3 } }
local owners
T.check(pcall(function() owners = Owner.findAll({}, { include = { "cars" } }) end),
    "hasMany eager loading over the ceiling does not raise")
T.eq(#Mock.log, 3, "the keys are sent in two IN batches")
T.eq(owners and #owners[1].cars, 1, "rows of the first batch are matched")
T.eq(owners and owners[3].cars[1].id, 12, "rows of the second batch are matched")

Mock.reset()
Mock.results[1] = { { id = 10, owner_id = 1 }, { id = 11, owner_id = 2 }, { id = 12, owner_id = 3 } }
Mock.results[2] = { { id = 1 }, { id = 2 } }
Mock.results[3] = { { id = 3 } }
local cars
T.check(pcall(function() cars = Car.findAll({}, { include = { "owner" } }) end),
    "belongsTo eager loading over the ceiling does not raise")
T.eq(cars and cars[3].owner and cars[3].owner.id, 3, "belongsTo rows of the last batch are matched")

Mock.reset()
Mock.results[1] = { { id = 1 }, { id = 2 }, { id = 3 } }
Mock.results[2] = { { id = 7, __pivot_fk = 1 } }
Mock.results[3] = { { id = 8, __pivot_fk = 3 } }
T.check(pcall(function() owners = Owner.findAll({}, { include = { "tags" } }) end),
    "belongsToMany eager loading over the ceiling does not raise")
T.eq(#Mock.log, 3, "the pivot keys are sent in two batches")
T.eq(owners and owners[3].tags[1].id, 8, "belongsToMany rows of the second batch are matched")

Mock.reset()
Mock.results[1] = { { id = 1 }, { id = 2 }, { id = 3 } }
Mock.results[2] = { { fk = 1, cnt = 4 } }
Mock.results[3] = { { fk = 3, cnt = 2 } }
local counts
T.check(pcall(function() counts = Owner.countByRelation("cars") end),
    "countByRelation over the ceiling does not raise")
T.eq(#Mock.log, 3, "countByRelation sends the keys in two batches")
T.eq(counts and counts[3].count, 2, "counts of the second batch are matched")
T.eq(counts and counts[2].count, 0, "a key without rows counts 0")

Builder.MAX_IN_VALUES = 0
Mock.reset()
Mock.results[1] = { { id = 1 } }
T.raises(function() Owner.findAll({}, { include = { "cars" } }) end,
    "an invalid MAX_IN_VALUES raises a library error", "[OrvexORM] Builder.MAX_IN_VALUES")

Builder.MAX_IN_VALUES = savedMax

-- ─── R7: key normalization ─────────────────────────────────────────

T.section("R7 numbers and numeric strings match in eager loading")

Mock.reset()
Mock.results[1] = { { id = 1 } }
Mock.results[2] = { { id = 10, owner_id = "1" } }
owners = Owner.findAll({}, { include = { "cars" } })
T.eq(#owners[1].cars, 1, "integer parent key matches a numeric-string child key")

Mock.reset()
Mock.results[1] = { { id = "2" } }
Mock.results[2] = { { id = 10, owner_id = 2.0 } }
owners = Owner.findAll({}, { include = { "cars" } })
T.eq(#owners[1].cars, 1, "numeric-string parent key matches a float-integer child key")

Mock.reset()
Mock.results[1] = { { id = 10, owner_id = "5" } }
Mock.results[2] = { { id = 5 } }
cars = Car.findAll({}, { include = { "owner" } })
T.eq(cars[1].owner and cars[1].owner.id, 5, "belongsTo matches across number / string keys")

Mock.reset()
Mock.results[1] = { { id = 1 } }
Mock.results[2] = { { id = 7, __pivot_fk = "1" } }
owners = Owner.findAll({}, { include = { "tags" } })
T.eq(#owners[1].tags, 1, "belongsToMany matches a numeric-string pivot key")

Mock.reset()
Mock.results[1] = { { id = 1 }, { id = "1" } }
Mock.results[2] = {}
Owner.findAll({}, { include = { "cars" } })
T.eq(#Mock.log[2].params, 1, "1 and '1' are sent once")

Mock.reset()
Mock.results[1] = { { id = 1 } }
Mock.results[2] = { { fk = "1", cnt = "3" } }
counts = Owner.countByRelation("cars")
T.eq(counts[1].count, 3, "countByRelation matches across number / string keys")

Mock.reset()
Mock.results[1] = { { id = 1 } }
Mock.results[2] = { { id = 10, owner_id = "01" } }
owners = Owner.findAll({}, { include = { "cars" } })
T.eq(#owners[1].cars, 0, "a non-canonical numeric string is not folded onto the number")

T.finish()
