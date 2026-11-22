-- tests/test_utils.lua
-- Validator and serializer (JSON, auto and date columns).
-- Run: docker run --rm -v "$(pwd)":/app -w /app nickblah/lua:5.4 lua tests/test_utils.lua

package.path = "./?/init.lua;./?.lua;" .. package.path

local Mock = require("tests.support.fivem_mock")
local T = require("tests.support.harness")

-- ─── Test: Validator ───────────────────────────────────────────────

T.section("Validator")

local Validator = require("utils.validator")

local ok, err = Validator.validate(
    { identifier = "license:abc", money = 500 },
    { identifier = "string", money = "number" }
)
T.eq(ok, true, "valid data passes")

ok, err = Validator.validate({ identifier = 123 }, { identifier = "string" })
T.eq(ok, false, "wrong type fails")

-- ─── Test: Automatic JSON columns ──────────────────────────────────

T.section("Automatic JSON Columns")

local Serializer = require("utils.serializer")

-- Explicit json type
local encoded = Serializer.encode({ x = 1, y = 2 }, "json")
T.eq(type(encoded), "string", "json encode: table → string")
local decoded = Serializer.decode(encoded, "json")
T.eq(type(decoded), "table", "json decode: string → table")
T.eq(decoded.x, 1, "json decode: correct value")

-- Auto type: table → JSON
local autoEncoded = Serializer.encode({ a = 1 }, "auto")
T.eq(type(autoEncoded), "string", "auto encode: table → string")

-- Auto type: JSON string → table
local autoDecoded = Serializer.decode('{"a":1,"b":2}', "auto")
T.eq(type(autoDecoded), "table", "auto decode: JSON string → table")
T.eq(autoDecoded.a, 1, "auto decode: correct value a")
T.eq(autoDecoded.b, 2, "auto decode: correct value b")

-- Auto type: non-JSON string stays string
local plainDecoded = Serializer.decode("hello world", "auto")
T.eq(type(plainDecoded), "string", "auto decode: plain string stays string")
T.eq(plainDecoded, "hello world", "auto decode: plain string unchanged")

-- Auto type: number stays number
local numDecoded = Serializer.decode(42, "auto")
T.eq(numDecoded, 42, "auto decode: number stays number")

-- Arrays and nested values round-trip through a real JSON codec
local inventory = { { item = "bread", count = 5 }, { item = "water", count = 2 } }
local roundTrip = Serializer.decode(Serializer.encode(inventory, "json"), "json")
T.eq(#roundTrip, 2, "json round-trip: array length kept")
T.eq(roundTrip[2].item, "water", "json round-trip: nested object inside array")
T.eq(roundTrip[1].count, 5, "json round-trip: numbers inside array")

local autoArray = Serializer.decode(Serializer.encode({ 1, 2, 3 }, "auto"), "auto")
T.eq(type(autoArray), "table", "auto round-trip: array decodes to a table")
T.eq(autoArray[3], 3, "auto round-trip: array values kept")

-- Strings that need escaping survive the round-trip unchanged
local tricky = { note = 'say "hi"\\path\nline2\ttab', label = "é€ \1" }
local trickyEncoded = Serializer.encode(tricky, "json")
T.eq(trickyEncoded:find("\n", 1, true), nil, "json encode: newline is escaped, not raw")
local trickyBack = Serializer.decode(trickyEncoded, "json")
T.eq(trickyBack.note, tricky.note, "json round-trip: quotes, backslash, newline, tab")
T.eq(trickyBack.label, tricky.label, "json round-trip: UTF-8 and control characters")

-- Auto type: a string that only looks like JSON stays a string
local fakeJson = Serializer.decode("[not json", "auto")
T.eq(fakeJson, "[not json", "auto decode: invalid JSON starting with '[' stays a string")

-- ─── Test: Date types in serializer ──────────────────────────────────

T.section("Date types in serializer")

do
    local Ser = OrvexSerializer

    -- date: 806716800 is a Unix timestamp
    local dateResult = Ser.decode(806716800, "date")
    T.eq(type(dateResult), "string", "date decode: returns a string")
    T.match(dateResult, "^%d%d%d%d%-%d%d%-%d%d$", "date decode: format YYYY-MM-DD")

    -- datetime: 1710000000 is a Unix timestamp
    local dtResult = Ser.decode(1710000000, "datetime")
    T.eq(type(dtResult), "string", "datetime decode: returns a string")
    T.match(dtResult, "^%d%d%d%d%-%d%d%-%d%d %d%d:%d%d:%d%d$", "datetime decode: format YYYY-MM-DD HH:MM:SS")

    -- timestamp type also converts
    local tsResult = Ser.decode(1710000000, "timestamp")
    T.eq(type(tsResult), "string", "timestamp decode: returns a string")
    T.match(tsResult, "^%d%d%d%d%-%d%d%-%d%d %d%d:%d%d:%d%d$", "timestamp decode: format YYYY-MM-DD HH:MM:SS")

    -- string values pass through unchanged
    -- oxmysql returns JS timestamps in milliseconds
    -- mysql2 parses DATETIME in the process's local time: decode formats in local time
    local localDateTime = os.date("%Y-%m-%d %H:%M:%S", 1710000000)
    local localDate = os.date("%Y-%m-%d", 1710000000)
    T.eq(Ser.decode(1710000000000, "datetime"), localDateTime, "datetime decode: milliseconds are converted to seconds")
    T.eq(Ser.decode(1710000000000, "timestamp"), localDateTime, "timestamp decode: milliseconds are converted to seconds")
    T.eq(Ser.decode(1710000000000, "date"), localDate, "date decode: milliseconds are converted to seconds")
    T.eq(Ser.decode(1710000000, "datetime"), localDateTime, "datetime decode: seconds stay seconds")
    T.eq(Ser.decode(1710000000123.0, "datetime"), localDateTime, "datetime decode: fractional milliseconds are floored")

    local strDate = Ser.decode("2024-01-15", "date")
    T.eq(strDate, "2024-01-15", "date decode: string passthrough unchanged")

    -- nil passes through
    local nilResult = Ser.decode(nil, "date")
    T.eq(nilResult, nil, "date decode: nil returns nil")
end

-- ─── Test: Shared helpers ──────────────────────────────────────────

T.section("Helpers: numbers, bound values and statement verbs")

local Helpers = require("utils.helpers")
local BoundValues = require("utils.bound_values")

T.eq(Helpers.isFiniteNumber(3), true, "isFiniteNumber: integer")
T.eq(Helpers.isFiniteNumber(-2.5), true, "isFiniteNumber: float")
T.eq(Helpers.isFiniteNumber(0 / 0), false, "isFiniteNumber: NaN")
T.eq(Helpers.isFiniteNumber(math.huge), false, "isFiniteNumber: infinity")
T.eq(Helpers.isFiniteNumber("3"), false, "isFiniteNumber: numeric string")

T.eq(BoundValues.isBindable("a"), true, "isBindable: string")
T.eq(BoundValues.isBindable(false), true, "isBindable: boolean")
T.eq(BoundValues.isBindable(-math.huge), false, "isBindable: infinity")
T.eq(BoundValues.isBindable({}), false, "isBindable: table")

T.eq(Helpers.sqlVerb("  select 1"), "SELECT", "sqlVerb: upper-cased first keyword")
T.eq(Helpers.sqlVerb("(SELECT 1) UNION (SELECT 2)"), "SELECT", "sqlVerb: skips opening parentheses")
T.eq(Helpers.sqlVerb(""), nil, "sqlVerb: nil for an empty statement")
T.eq(Helpers.isReadVerb("WITH"), true, "isReadVerb: WITH is routed as a read")
T.eq(Helpers.isReadVerb("UPDATE"), false, "isReadVerb: UPDATE is a write")

T.eq(table.concat(Validator.SUPPORTED_TYPES, ", "), "string, exact_string, number, float, boolean, json, auto, date, datetime, timestamp",
    "Validator.SUPPORTED_TYPES lists every type in documentation order")
for _, fieldType in ipairs(Validator.SUPPORTED_TYPES) do
    T.eq(Validator.isKnownType(fieldType), true, "isKnownType: " .. fieldType)
end

-- ─── Test: float field type ────────────────────────────────────────

T.section("float field type")

local okFloat = Validator.validate({ price = 1.5 }, { price = "float" })
T.eq(okFloat, true, "float accepts a decimal number")
local okFloatString = Validator.validate({ price = "cheap" }, { price = "float" })
T.eq(okFloatString, false, "float rejects a string")

-- ─── Test: error prefix ────────────────────────────────────────────

T.section("error prefix")

local HelpersLib = require("utils.helpers")
local _, rawError = pcall(HelpersLib.raise, "something broke")
T.eq(tostring(rawError):find("[OrvexORM] something broke", 1, true) ~= nil, true,
    "Helpers.raise adds the [OrvexORM] prefix")
local _, prefixedError = pcall(HelpersLib.raise, "[OrvexORM] already prefixed")
local _, prefixCount = tostring(prefixedError):gsub("%[OrvexORM%]", "")
T.eq(prefixCount, 1, "Helpers.raise does not repeat an existing prefix")
local _, ensureError = pcall(HelpersLib.ensure, false, "check failed")
T.eq(tostring(ensureError):find("[OrvexORM] check failed", 1, true) ~= nil, true,
    "Helpers.ensure adds the [OrvexORM] prefix")

-- ─── Statement verbs skip comments ─────────────────────────────────

do
    local Helpers     = require("utils.helpers")


    T.section("SqlVerb / isReadStatement skip comments")

    T.eq(Helpers.sqlVerb("/* bans */ SELECT * FROM bans"), "SELECT", "sqlVerb skips a block comment")
    T.eq(Helpers.sqlVerb("-- note\nSELECT 1"), "SELECT", "sqlVerb skips a -- comment")
    T.eq(Helpers.sqlVerb("# note\n  (SELECT 1)"), "SELECT", "sqlVerb skips a # comment")
    T.eq(Helpers.sqlVerb("/* a */ -- b\n/* c */ DELETE FROM t"), "DELETE", "sqlVerb skips several comments")
    T.eq(Helpers.sqlVerb("/*! UPDATE t SET a = 1 */ SELECT 1"), nil, "sqlVerb does not skip an executable comment")
    T.eq(Helpers.sqlVerb("/*M!100000 INSERT INTO t VALUES (1) */ SELECT 1"), nil,
        "sqlVerb does not skip a MariaDB executable comment")
    T.eq(Helpers.isReadStatement("/*M!100000 DELETE FROM t */ SELECT 1"), false,
        "a MariaDB executable comment is not routed as a read")
    T.eq(Helpers.sqlVerb("/*M note */ SELECT 1"), "SELECT", "a comment starting with M is still skipped")
    T.eq(Helpers.sqlVerb("/* unterminated SELECT"), nil, "sqlVerb: nil for an unterminated comment")
    T.eq(Helpers.sqlVerb("WITH x AS (SELECT 1) UPDATE t SET a = 1"), "WITH", "sqlVerb still reports WITH")

    T.eq(Helpers.isReadStatement("/* bans */ SELECT * FROM bans"), true, "a commented SELECT is a read")
    T.eq(Helpers.isReadStatement("CALL get_users()"), true, "CALL is a read")
    T.eq(Helpers.isReadStatement("WITH x AS (SELECT id FROM t) SELECT * FROM x"), true, "WITH ... SELECT is a read")
    T.eq(Helpers.isReadStatement("WITH x AS (SELECT id FROM t) UPDATE t JOIN x USING (id) SET a = 1"), false,
        "WITH ... UPDATE is a write")
    T.eq(Helpers.isReadStatement("WITH RECURSIVE `update` (n) AS (SELECT 1) DELETE FROM t WHERE id IN (SELECT n FROM `update`)"),
        false, "WITH ... DELETE is a write, quoted names ignored")
    T.eq(Helpers.isReadStatement("WITH x AS (SELECT 'it\\'s') SELECT * FROM x"), true,
        "WITH whose statement verb cannot be told stays a read, as before")
    T.eq(Helpers.isReadStatement("UPDATE t SET a = 1"), false, "UPDATE is a write")
    T.eq(Helpers.isReadVerb("CALL"), false, "isReadVerb keeps CALL out (cache invalidation flushes for procedures)")
end

T.finish()
