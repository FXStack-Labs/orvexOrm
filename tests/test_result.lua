-- tests/test_result.lua
-- database/result.lua: normalized result shape, binary marker (base64) and legacy results.
-- Run: docker run --rm -v "$(pwd)":/app -w /app nickblah/lua:5.4 lua tests/test_result.lua

package.path = "./?/init.lua;./?.lua;" .. package.path

local T = require("tests.support.harness")
local Result = require("database.result")

local ALL_BYTES = {}
for byte = 0, 255 do ALL_BYTES[#ALL_BYTES + 1] = string.char(byte) end
ALL_BYTES = table.concat(ALL_BYTES)

T.section("base64")

T.eq(Result.base64Encode(""), "", "empty string encodes to empty")
T.eq(Result.base64Encode("f"), "Zg==", "1 byte gets two padding characters")
T.eq(Result.base64Encode("fo"), "Zm8=", "2 bytes get one padding character")
T.eq(Result.base64Encode("foobar"), "Zm9vYmFy", "RFC 4648 vector foobar")
T.eq(Result.base64Decode("Zm9vYmE="), "fooba", "RFC 4648 vector fooba decodes")
T.eq(Result.base64Decode(Result.base64Encode(ALL_BYTES)), ALL_BYTES, "every byte 0x00-0xFF survives a round trip")
T.eq(Result.base64Encode("\0\255\128"), "AP+A", "binary bytes encode like the driver (Buffer.toString('base64'))")
T.raises(function() Result.base64Decode("not base64!") end, "invalid characters are refused", "base64")
T.raises(function() Result.base64Decode("Zg=") end, "a length that is not a multiple of 4 is refused", "base64")

T.section("binary marker")

local marker = Result.binary("\0\255")
T.eq(marker.__orvex_b64, "AP8=", "Result.binary builds the marker the driver decodes")
T.check(Result.isBinary(marker), "isBinary recognizes the marker")
T.check(not Result.isBinary({ __orvex_b64 = "AA==", extra = 1 }), "a table with other keys is not a marker")
T.check(not Result.isBinary("AP8="), "a string is not a marker")
T.raises(function() Result.binary(12) end, "Result.binary refuses a non-string", "string")

T.section("fromWire")

local wire = {
    rows = { { id = 1, data = { __orvex_b64 = "AP8=" }, name = "a" }, { id = 2 } },
    columns = { "id", "data", "name" },
    affectedRows = 0,
    changedRows = 0,
    insertId = nil,
    warnings = 1,
    durationMs = 1.5,
    waitMs = 0.25,
}
local result = Result.fromWire(wire)
T.eq(result.rows[1].data, "\0\255", "a BLOB marker is decoded into a binary Lua string")
T.eq(result.rows[1].name, "a", "other values are kept")
T.eq(result.rows[2].data, nil, "NULL stays an absent key")
T.eq(wire.rows[1].data.__orvex_b64, "AP8=", "the wire rows are not modified")
T.eq(result.columns[2], "data", "columns are kept")
T.eq(result.warnings, 1, "warnings are kept")
T.eq(result.durationMs, 1.5, "durationMs is kept")
T.eq(result.waitMs, 0.25, "waitMs is kept")

local write = Result.fromWire({ rows = {}, affectedRows = 3, changedRows = 2, insertId = 42, warnings = 0 })
T.eq(write.affectedRows, 3, "affectedRows (rows found)")
T.eq(write.changedRows, 2, "changedRows")
T.eq(write.insertId, 42, "insertId")
T.eq(Result.fromWire({ rows = {}, affectedRows = 0, insertId = 0 }).insertId, nil, "insertId 0 reads as nil")
T.eq(Result.fromWire({ rows = {}, insertId = "9007199254740993" }).insertId, "9007199254740993",
    "an insertId beyond 2^53 stays a string")
T.eq(#Result.fromWire({}).rows, 0, "a value without rows gets an empty rows table")
T.eq(Result.fromWire({}).affectedRows, 0, "a value without affectedRows reads 0")

T.section("fromLegacy (AutoDriver results)")

local rows = Result.fromLegacy({ { id = 1 }, { id = 2 } })
T.eq(#rows.rows, 2, "a list of rows becomes rows")
T.eq(rows.affectedRows, 0, "rows imply no affected rows")
local okPacket = Result.fromLegacy({ affectedRows = 2, insertId = 7, changedRows = 1 })
T.eq(okPacket.affectedRows, 2, "an oxmysql write result keeps affectedRows")
T.eq(okPacket.insertId, 7, "and insertId")
T.eq(#okPacket.rows, 0, "and has no rows")
T.eq(Result.fromLegacy(5).affectedRows, 5, "a number is the affected row count")
T.eq(#Result.fromLegacy(nil).rows, 0, "nil gives an empty result")

T.section("Serializer keeps binary markers")

json = json or require("tests.support.json")
local Serializer = require("utils.serializer")
local binaryValue = Result.binary("\0\1")
T.eq(Serializer.encode(binaryValue, "json"), binaryValue, "a json field keeps an ORM.binary() value as is")
T.eq(Serializer.encode(binaryValue, "auto"), binaryValue, "an auto field too")
local row = Serializer.encodeRow({ data = binaryValue, meta = { a = 1 } }, { data = true, meta = true })
T.eq(row.data, binaryValue, "encodeRow leaves the marker for the driver")
T.eq(type(row.meta), "string", "and still encodes the other tables")

T.finish()
