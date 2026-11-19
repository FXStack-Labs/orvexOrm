-- tests/test_audit_review.lua
-- Final review of the audit fixes: cross-batch behaviours not covered by
-- the batch suites (ORM.NULL used as a condition value).

package.path = "./?/init.lua;./?.lua;" .. package.path

local Mock = require("tests.support.fivem_mock")
local T = require("tests.support.harness")

local reset = Mock.reset

local ORM = require("core.orm")

local NULL_IN_CONDITION = "ORM.NULL is only a write value"

-- ─── ORM.NULL refused as a condition value, with an explicit message ─

T.section("ORM.NULL in a where or a raw param names whereNull()")

local Player = ORM.model("r_players", { id = "number", job = "string" }, { softDelete = true })
local Plain = ORM.model("r_plain", { id = "number", job = "string" })

reset()
T.raises(function() Player.findAll({ job = ORM.NULL }) end,
    "builder where (soft delete model) refuses ORM.NULL", NULL_IN_CONDITION)
T.raises(function() Plain.findAll({ job = ORM.NULL }) end,
    "fast path where refuses ORM.NULL", NULL_IN_CONDITION)
T.raises(function() Plain.update({ job = "x" }, { job = ORM.NULL }) end,
    "update where refuses ORM.NULL", NULL_IN_CONDITION)
T.raises(function() Plain.query():where("job", "!=", ORM.NULL):get() end,
    "operator where refuses ORM.NULL", NULL_IN_CONDITION)
T.raises(function() ORM.raw("SELECT ?", { ORM.NULL }) end,
    "raw params refuse ORM.NULL", NULL_IN_CONDITION)
T.raises(function() Plain.query():whereRaw("job = ?", { ORM.NULL }):get() end,
    "whereRaw params refuse ORM.NULL", NULL_IN_CONDITION)
T.check(#Mock.log == 0, "no statement reaches the driver")

reset()
T.check(pcall(function() Plain.update({ job = ORM.NULL }, { id = 1 }) end),
    "ORM.NULL is still accepted as a written value")

T.finish()
