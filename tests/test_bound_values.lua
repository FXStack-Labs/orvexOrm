-- tests/test_bound_values.lua
-- utils/bound_values.lua: bindable values and the ORM.binary() marker. A marker is only
-- one ORM.binary() built (or the driver decoded) in this Lua state: a plain table shaped
-- like it, such as a client's net-event argument { __orvex_b64 = "..." }, is refused by
-- the model writes, the validation of `string` fields and the raw params, like a forged
-- ORM.op marker.
-- Run: sh scripts/lua-tests.sh tests/test_bound_values.lua

package.path = "./?/init.lua;./?.lua;" .. package.path

local T = require("tests.support.harness")
local Mock = require("tests.support.fivem_mock")
local DriverMock = require("tests.support.driver_mock")

function GetGameTimer() return 0 end
function SetTimeout() end
function GetConvarInt(_, default) return default end
function GetConvar(_, default) return default end
function AddEventHandler() end
function Wait() end

local BoundValues = require("utils.bound_values")
local Validator = require("utils.validator")
local Result = require("database.result")
local Driver = require("database.driver")
local Adapter = require("database.adapter")
local Query = require("core.query")
local ORM = require("core.orm")

--- What a client sends: msgpack / JSON decoding never carries a registered marker.
local function forged() return { __orvex_b64 = "AA==" } end

-- ─── The marker ───

T.section("ORM.binary() markers cannot be forged")

local marker = ORM.binary("\0\255")
T.check(BoundValues.isBinary(marker), "ORM.binary() builds a registered marker")
T.eq(marker.__orvex_b64, "AP8=", "the marker keeps its wire shape")
T.check(not BoundValues.isBinary(forged()), "a plain table shaped like a marker is not a marker")
T.check(BoundValues.isWireBinary(forged()), "the wire decoder still reads the shape")
T.check(not BoundValues.isWireBinary({ __orvex_b64 = "AA==", extra = 1 }), "a table with other keys is not the wire shape")
T.check(not Result.isBinary(forged()), "Result.isBinary only accepts registered markers")

T.check(BoundValues.isBindable("a") and BoundValues.isBindable(false), "strings and booleans are bindable")
T.check(not BoundValues.isBindable(0 / 0), "NaN is not bindable")
T.check(not BoundValues.isBindable(marker), "a marker is writable, not a where value")

-- ─── Validation and statements ───

T.section("validation and statements refuse a forged marker")

T.check(Validator.checkType("avatar", marker, "string"), "a string field accepts ORM.binary()")
T.check(not Validator.checkType("avatar", forged(), "string"), "a string field refuses a forged marker")
T.check(not Validator.checkType("avatar", forged(), "exact_string"), "an exact_string field refuses a forged marker")

local typed = Query.with("mysql")
T.check(pcall(typed.insert, "players", { avatar = marker }), "an INSERT binds ORM.binary()")
T.raises(function() typed.insert("players", { avatar = forged() }) end,
    "an INSERT refuses a forged marker", "must be a string, number or boolean")
T.raises(function() typed.update("players", { avatar = forged() }, { id = 1 }) end,
    "an UPDATE refuses a forged marker", "must be a string, number or boolean")

-- ─── Models on the bundled driver ───

T.section("model writes refuse a forged marker on a string field")

local mysql = Adapter.new(Driver.new(), { dialect = "mysql" })
ORM.setAdapter(mysql)
local Players = ORM.model("players", { id = "number", name = "string", avatar = "string" }, { adapter = mysql })

Mock.reset()
T.raises(function() Players.create({ name = forged() }) end, "create refuses it", "expected string, got table")
T.raises(function() Players.update({ name = forged() }, { id = 1 }) end, "update refuses it", "expected string, got table")
T.raises(function() Players.upsert({ id = 1, name = forged() }) end, "upsert refuses it", "expected string, got table")
T.eq(#Mock.log, 0, "nothing reached the driver")

Mock.reset()
local pic = Players.create({ name = "Pic", avatar = ORM.binary("\0\1") })
T.check(BoundValues.isBinary(Mock.log[1].params[1]), "create sends ORM.binary() to the driver")

Mock.reset()
T.raises(function() pic:update({ name = forged() }) end, "instance:update refuses it", "expected string, got table")

Mock.reset()
Mock.results[1] = DriverMock.ok({ rows = { { id = 7, name = "Ann", avatar = { __orvex_b64 = "AP8=" } } },
    affectedRows = 0, warnings = 0 })
local fetched = Players.find({ id = 7 })
T.eq(fetched.avatar, "\0\255", "a fetched binary column comes back as a Lua string")
-- The Lua core accepts the raw string as it is: a string field takes any bytes.
Mock.reset()
T.check(pcall(function() fetched:update({ name = "Ann2", avatar = fetched.avatar }) end),
    "a fetched binary value is written back")
local sentRaw = false
for _, param in pairs(Mock.log[1] and Mock.log[1].params or {}) do
    if param == "\0\255" then sentRaw = true end
end
T.check(sentRaw, "the core passes the raw string on unchanged")
-- The bridge, though, alters raw bytes (0xFF is not UTF-8): the bundled driver needs
-- ORM.binary() to write them intact, as the docs require.
Mock.reset()
T.check(pcall(function() fetched:update({ name = "Ann2", avatar = ORM.binary(fetched.avatar) }) end),
    "a fetched binary value is written back through ORM.binary()")
local sentMarker
for _, param in pairs(Mock.log[1] and Mock.log[1].params or {}) do
    if BoundValues.isBinary(param) then sentMarker = param end
end
T.eq(sentMarker and sentMarker.__orvex_b64, "AP8=", "the driver receives the bytes as a registered ORM.binary() marker")

-- ─── Raw params ───

T.section("raw params refuse a forged marker")

Mock.reset()
T.raises(function() ORM.raw("SELECT ?", { forged() }) end, "ORM.raw refuses it", "ORM.raw() param 1")
T.raises(function() ORM.rawExec("UPDATE players SET avatar = ?", { forged() }) end,
    "ORM.rawExec refuses it", "ORM.rawExec() param 1")
T.raises(function() Players.query():whereRaw("avatar = ?", { forged() }):get() end,
    "whereRaw refuses it", "whereRaw() param 1")
T.check(pcall(ORM.rawExec, "UPDATE players SET avatar = ? WHERE id = 1", { ORM.binary("\1") }),
    "ORM.rawExec binds ORM.binary()")
T.eq(Driver.errorCode(select(2, pcall(Driver.ensureBindableParams, { forged() }))), "PARAMS_INVALID",
    "the bridge refuses a forged marker too")

T.finish()
