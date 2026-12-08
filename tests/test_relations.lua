-- tests/test_relations.lua
-- Relations: lazy and eager loading, whereHas, countByRelation, nested writes, inline relations.
-- Run: sh scripts/lua-tests.sh tests/test_relations.lua

package.path = "./?/init.lua;./?.lua;" .. package.path

local Mock = require("tests.support.fivem_mock")
local T = require("tests.support.harness")

local dbLog, mockResults, txLog = Mock.log, Mock.results, Mock.txLog
local reset = Mock.reset

-- ─── Fixtures ──────────────────────────────────────────────────────

local ORM = require("core.orm")

local User = ORM.model("users", {
    identifier = "string",
    money      = "number",
    job        = "string",
}, { primaryKey = "identifier" })

-- ─── Test: Relations ───────────────────────────────────────────────

T.section("Relations")

reset()
local Profile = ORM.model("profiles", {
    id = "number", user_id = "string", bio = "string",
}, { primaryKey = "id" })

local Vehicle = ORM.model("vehicles", {
    id = "number", owner_id = "string", plate = "string",
}, { primaryKey = "id" })

local Role = ORM.model("roles", {
    id = "number", name = "string",
}, { primaryKey = "id" })

User.hasOne("profile", Profile, { foreignKey = "user_id" })
User.hasMany("vehicles", Vehicle, { foreignKey = "owner_id" })
Vehicle.belongsTo("owner", User, { foreignKey = "owner_id" })
User.belongsToMany("roles", Role, {
    pivot = "user_roles", foreignKey = "user_id", otherKey = "role_id",
})

-- hasOne
reset()
mockResults[1] = { { identifier = "license:abc", money = 500, job = "police" } }
mockResults[2] = { { id = 1, user_id = "license:abc", bio = "Hello" } }
local u = User.find({ identifier = "license:abc" })
local profile = u:get("profile")
T.eq(profile.bio, "Hello", "hasOne returns correct data")

-- hasMany
reset()
mockResults[1] = { { identifier = "license:abc", money = 500, job = "police" } }
mockResults[2] = {
    { id = 1, owner_id = "license:abc", plate = "ABC123" },
    { id = 2, owner_id = "license:abc", plate = "XYZ789" },
}
u = User.find({ identifier = "license:abc" })
local vehicles = u:get("vehicles")
T.eq(#vehicles, 2, "hasMany returns multiple instances")

-- belongsTo
reset()
mockResults[1] = { { id = 1, owner_id = "license:abc", plate = "ABC123" } }
mockResults[2] = { { identifier = "license:abc", money = 500, job = "police" } }
local car = Vehicle.find({ plate = "ABC123" })
local owner = car:get("owner")
T.eq(owner.identifier, "license:abc", "belongsTo returns correct owner")

-- belongsToMany
reset()
mockResults[1] = { { identifier = "license:abc", money = 500, job = "police" } }
mockResults[2] = { { id = 1, name = "admin" }, { id = 2, name = "mod" } }
u = User.find({ identifier = "license:abc" })
local roles = u:get("roles")
T.eq(#roles, 2, "belongsToMany returns multiple")
T.match(dbLog[2].sql, "INNER JOIN `user_roles`", "belongsToMany uses JOIN")

-- attach / detach
reset()
mockResults[1] = { { identifier = "license:abc", money = 500, job = "police" } }
u = User.find({ identifier = "license:abc" })
reset()
u:attach("roles", { id = 5, name = "vip" })
T.match(dbLog[1].sql, "INSERT INTO `user_roles`", "attach inserts pivot")
reset()
u:detach("roles", { id = 5, name = "vip" })
T.match(dbLog[1].sql, "DELETE FROM `user_roles`", "detach deletes pivot")

-- ─── Test: Eager Loading ──────────────────────────────────────────

T.section("Eager Loading")

reset()
-- Setup models with relations (reuse existing)
local EUser = ORM.model("eusers", {
    identifier = "string",
    money      = "number",
}, { primaryKey = "identifier" })

local EProfile = ORM.model("eprofiles", {
    id = "number", user_id = "string", bio = "string",
}, { primaryKey = "id" })

EUser.hasOne("profile", EProfile, { foreignKey = "user_id" })

reset()
mockResults[1] = { { identifier = "license:eager", money = 500 } }
mockResults[2] = { { id = 1, user_id = "license:eager", bio = "Hello" } }
local eager = EUser.find({ identifier = "license:eager" }, { include = { "profile" } })
T.eq(eager.profile.bio, "Hello", "eager loading: profile loaded automatically")

-- ─── Test: whereHas ──────────────────────────────────────────────

T.section("whereHas")

reset()
local WHUser = ORM.model("wh_users", {
    id         = "number",
    identifier = "string",
    money      = "number",
}, { primaryKey = "id" })

local WHVehicle = ORM.model("wh_vehicles", {
    id       = "number",
    owner_id = "number",
    plate    = "string",
}, { primaryKey = "id" })

WHUser.hasMany("vehicles", WHVehicle, { foreignKey = "owner_id" })

reset()
mockResults[1] = { { id = 1, identifier = "license:wh1", money = 500 } }
local whBuilder = WHUser.whereHas("vehicles")
local whResults = whBuilder:get()
T.eq(#whResults, 1, "whereHas: returns users with vehicles")
T.match(dbLog[1].sql, "EXISTS", "whereHas: SQL contains EXISTS")
T.match(dbLog[1].sql, "wh_vehicles", "whereHas: SQL references related table")

-- whereHas with callback
reset()
mockResults[1] = { { id = 2, identifier = "license:wh2", money = 300 } }
local whBuilder2 = WHUser.whereHas("vehicles", function(b)
    b:where({ plate = "ABC123" })
end)
local whResults2 = whBuilder2:get()
T.eq(#whResults2, 1, "whereHas with callback: returns filtered results")
T.match(dbLog[1].sql, "plate", "whereHas with callback: SQL contains filter column")

-- ─── Test: countByRelation ──────────────────────────────────────

T.section("countByRelation")

reset()
mockResults[1] = { { id = 1, identifier = "license:cr1", money = 100 } }
mockResults[2] = { { fk = 1, cnt = 3 } }
local crResults = WHUser.countByRelation("vehicles", { id = 1 })
T.eq(#crResults, 1, "countByRelation: returns result entries")
T.eq(crResults[1].count, 3, "countByRelation: count is correct")
T.eq(crResults[1].instance._count_vehicles, 3, "countByRelation: _count_ field set on instance")
T.match(dbLog[2].sql, "GROUP BY", "countByRelation: single GROUP BY query")

-- ─── Test: Nested Writes (createWith) ────────────────────────────

T.section("Nested Writes")

reset()
local NWUser = ORM.model("nw_users", {
    id   = "number",
    name = "string",
}, { primaryKey = "id" })

local NWProfile = ORM.model("nw_profiles", {
    id      = "number",
    user_id = "number",
    bio     = "string",
}, { primaryKey = "id" })

local NWPost = ORM.model("nw_posts", {
    id      = "number",
    user_id = "number",
    title   = "string",
}, { primaryKey = "id" })

NWUser.hasOne("profile", NWProfile, { foreignKey = "user_id" })
NWUser.hasMany("posts", NWPost, { foreignKey = "user_id" })

-- Test hasOne nested write
reset()
mockResults[1] = 1     -- insert user → id=1
local nwUser = NWUser.createWith({
    name = "Alice",
    profile = { bio = "Hello World" },
})
T.eq(nwUser.name, "Alice", "nested write hasOne: parent created")
T.eq(#dbLog, 1, "nested write hasOne: parent INSERT outside the transaction")
T.eq(#txLog, 1, "nested write hasOne: profile written in a transaction")
T.match(txLog[1][1].query, "nw_profiles", "nested write hasOne: profile INSERT references correct table")
T.match(txLog[1][1].query, "user_id", "nested write hasOne: profile INSERT includes FK")

-- Test hasMany nested write
reset()
mockResults[1] = 2     -- insert user → id=2
local nwUser2 = NWUser.createWith({
    name = "Bob",
    posts = {
        { title = "Post 1" },
        { title = "Post 2" },
    },
})
T.eq(nwUser2.name, "Bob", "nested write hasMany: parent created")
T.eq(#dbLog, 1, "nested write hasMany: parent INSERT outside the transaction")
T.eq(#txLog[1], 1, "nested write hasMany: posts use a single multi-row INSERT")
T.match(txLog[1][1].query, "VALUES %(%?, %?%), %(%?, %?%)", "nested write hasMany: one row per post")

-- ─── Test: Inline relations ─────────────────────────────────────

T.section("Inline relations")

reset()
local IRUser = ORM.model("ir_users", {
    identifier = "string",
    money      = "number",
}, {
    primaryKey = "identifier",
    relations = function(M)
        local IRProfile = ORM.model("ir_profiles", {
            id = "number", user_id = "string", bio = "string",
        }, { primaryKey = "id" })
        M.hasOne("profile", IRProfile, { foreignKey = "user_id" })
    end,
})

-- Apply relations
IRUser.applyRelations()

-- Test the relation works
reset()
mockResults[1] = { { identifier = "license:ir1", money = 500 } }
mockResults[2] = { { id = 1, user_id = "license:ir1", bio = "Inline!" } }
local irUser = IRUser.find({ identifier = "license:ir1" })
local irProfile = irUser:get("profile")
T.eq(irProfile.bio, "Inline!", "inline relations: hasOne works after applyRelations")

-- findAll with include (batched eager loading)
T.section("findAll include (batched)")

reset()
local ELUser = ORM.model("el_users", {
    id   = "number",
    name = "string",
}, { primaryKey = "id" })
local ELVehicle = ORM.model("el_vehicles", {
    id       = "number",
    owner_id = "number",
    plate    = "string",
}, { primaryKey = "id" })
ELUser.hasMany("vehicles", ELVehicle, { foreignKey = "owner_id" })

mockResults[1] = { { id = 1, name = "A" }, { id = 2, name = "B" } }
mockResults[2] = {
    { id = 10, owner_id = 1, plate = "AAA" },
    { id = 11, owner_id = 1, plate = "BBB" },
    { id = 12, owner_id = 2, plate = "CCC" },
}
local users = ELUser.all({ include = { "vehicles" } })
T.eq(#dbLog, 2, "include: exactly 2 queries (no N+1)")
T.match(dbLog[2].sql, "IN %(", "include: uses whereIn batch query")
T.eq(#users[1].vehicles, 2, "include: first user has 2 vehicles")
T.eq(#users[2].vehicles, 1, "include: second user has 1 vehicle")
T.eq(users[1].vehicles[1].plate, "AAA", "include: related rows wrapped")

-- ─── Self-referencing relations, key batches and key normalization ───

do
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

    -- ─── Self-referencing whereHas ─────────────────────────────────────

    T.section("whereHas on a relation to the same table")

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

    -- ─── Key batches ───────────────────────────────────────────────────

    T.section("Eager loading and countByRelation past MAX_IN_VALUES")

    local savedMax = Builder.MAX_IN_VALUES
    Builder.MAX_IN_VALUES = 2

    Mock.reset()
    Mock.results[1] = { { id = 1 }, { id = 2 }, { id = 3 } }
    Mock.results[2] = { { id = 10, owner_id = 1 }, { id = 11, owner_id = 2 } }
    Mock.results[3] = { { id = 12, owner_id = 3 } }
    local owners
    T.check(pcall(function() owners = Owner.all({ include = { "cars" } }) end),
        "hasMany eager loading over the ceiling does not raise")
    T.eq(#Mock.log, 3, "the keys are sent in two IN batches")
    T.eq(owners and #owners[1].cars, 1, "rows of the first batch are matched")
    T.eq(owners and owners[3].cars[1].id, 12, "rows of the second batch are matched")

    Mock.reset()
    Mock.results[1] = { { id = 10, owner_id = 1 }, { id = 11, owner_id = 2 }, { id = 12, owner_id = 3 } }
    Mock.results[2] = { { id = 1 }, { id = 2 } }
    Mock.results[3] = { { id = 3 } }
    local cars
    T.check(pcall(function() cars = Car.all({ include = { "owner" } }) end),
        "belongsTo eager loading over the ceiling does not raise")
    T.eq(cars and cars[3].owner and cars[3].owner.id, 3, "belongsTo rows of the last batch are matched")

    Mock.reset()
    Mock.results[1] = { { id = 1 }, { id = 2 }, { id = 3 } }
    Mock.results[2] = { { id = 7, __pivot_fk = 1 } }
    Mock.results[3] = { { id = 8, __pivot_fk = 3 } }
    T.check(pcall(function() owners = Owner.all({ include = { "tags" } }) end),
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
    T.raises(function() Owner.all({ include = { "cars" } }) end,
        "an invalid MAX_IN_VALUES raises a library error", "[OrvexORM] Builder.MAX_IN_VALUES")

    Builder.MAX_IN_VALUES = savedMax

    -- ─── Key normalization ─────────────────────────────────────────────

    T.section("Numbers and numeric strings match in eager loading")

    Mock.reset()
    Mock.results[1] = { { id = 1 } }
    Mock.results[2] = { { id = 10, owner_id = "1" } }
    owners = Owner.all({ include = { "cars" } })
    T.eq(#owners[1].cars, 1, "integer parent key matches a numeric-string child key")

    Mock.reset()
    Mock.results[1] = { { id = "2" } }
    Mock.results[2] = { { id = 10, owner_id = 2.0 } }
    owners = Owner.all({ include = { "cars" } })
    T.eq(#owners[1].cars, 1, "numeric-string parent key matches a float-integer child key")

    Mock.reset()
    Mock.results[1] = { { id = 10, owner_id = "5" } }
    Mock.results[2] = { { id = 5 } }
    cars = Car.all({ include = { "owner" } })
    T.eq(cars[1].owner and cars[1].owner.id, 5, "belongsTo matches across number / string keys")

    Mock.reset()
    Mock.results[1] = { { id = 1 } }
    Mock.results[2] = { { id = 7, __pivot_fk = "1" } }
    owners = Owner.all({ include = { "tags" } })
    T.eq(#owners[1].tags, 1, "belongsToMany matches a numeric-string pivot key")

    Mock.reset()
    Mock.results[1] = { { id = 1 }, { id = "1" } }
    Mock.results[2] = {}
    Owner.all({ include = { "cars" } })
    T.eq(#Mock.log[2].params, 1, "1 and '1' are sent once")

    Mock.reset()
    Mock.results[1] = { { id = 1 } }
    Mock.results[2] = { { fk = "1", cnt = "3" } }
    counts = Owner.countByRelation("cars")
    T.eq(counts[1].count, 3, "countByRelation matches across number / string keys")

    Mock.reset()
    Mock.results[1] = { { id = 1 } }
    Mock.results[2] = { { id = 10, owner_id = "01" } }
    owners = Owner.all({ include = { "cars" } })
    T.eq(#owners[1].cars, 0, "a non-canonical numeric string is not folded onto the number")
end

-- ─── Definitions are checked where they are written ────────────────

T.section("Relation definitions are checked")

do
    local Parent = ORM.model("def_parents", { id = "number", name = "string" })
    local Child = ORM.model("def_children", { id = "number", parent_id = "number" })

    for _, method in ipairs({ "hasOne", "hasMany", "belongsTo" }) do
        T.raises(function() Parent[method]("rel_" .. method, Child) end,
            method .. " without options requires opts.foreignKey", "requires opts.foreignKey")
        T.raises(function() Parent[method]("rel_" .. method, Child, { localKey = "id" }) end,
            method .. " without foreignKey is refused", "requires opts.foreignKey")
        T.raises(function() Parent[method]("rel_" .. method, Child, 42) end,
            method .. ": opts must be a table", "opts must be a table")
        T.raises(function() Parent[method]("rel_" .. method, nil, { foreignKey = "parent_id" }) end,
            method .. ": a nil related model is refused", "relatedModel must be a model")
        T.raises(function() Parent[method]("rel_" .. method, {}, { foreignKey = "parent_id" }) end,
            method .. ": a table that is not a model is refused", "relatedModel must be a model")
        T.raises(function() Parent[method](nil, Child, { foreignKey = "parent_id" }) end,
            method .. ": a nil name is refused", "name must be a string")
    end
    T.raises(function()
        Parent.belongsToMany("tags", {}, { pivot = "p", foreignKey = "a", otherKey = "b" })
    end, "belongsToMany: a table that is not a model is refused", "relatedModel must be a model")
    T.raises(function()
        Parent.belongsToMany("tags", Child, nil)
    end, "belongsToMany without options names the missing option", "requires opts.pivot")
    T.raises(function() ORM.model("def_deferred", { id = "number" }, { relations = 42 }) end,
        "opts.relations must be a function", "opts.relations must be a function")

    Parent.hasMany("children", Child, { foreignKey = "parent_id" })
    T.raises(function() Parent.whereHas("children", "x") end, "whereHas: a callback that is not a function is refused",
        "callback must be a function")
    T.check(pcall(Parent.whereHas, "children"), "whereHas without callback is still accepted")
    T.check(pcall(Parent.whereHas, "children", false), "whereHas with a false callback (cond and fn) is still accepted")
end

T.finish()
