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

-- ─── Characterization (A-08): the fast codec matches the frozen one byte for byte ───

T.section("base64 characterization (A-08)")

local Reference = require("tests.support.base64_reference")

--- The error a call raises, or nil.
local function failure(fn, ...)
    local ok, err = pcall(fn, ...)
    if ok then return nil end
    return err
end

--- Whether the codec and the reference agree on `text`: same bytes, or the same error.
local function decodesLikeReference(text)
    local okNew, new = pcall(Result.base64Decode, text)
    local okRef, ref = pcall(Reference.decode, text)
    return okNew == okRef and new == ref
end

local byteMismatch
for byte = 0, 255 do
    local single = string.char(byte)
    if Result.base64Encode(single) ~= Reference.encode(single)
        or Result.base64Decode(Reference.encode(single)) ~= single then
        byteMismatch = byte
        break
    end
end
T.eq(byteMismatch, nil, "every single byte 0..255 encodes and decodes like the reference")
T.eq(Result.base64Encode(ALL_BYTES), Reference.encode(ALL_BYTES), "the 256 bytes in a row encode like the reference")
T.eq(Result.base64Encode(ALL_BYTES:reverse()), Reference.encode(ALL_BYTES:reverse()),
    "the 256 bytes in reverse encode like the reference")

for length = 0, 3 do
    local bytes = ("\255\0\128"):rep(2):sub(1, length)
    local text = Result.base64Encode(bytes)
    T.eq(text, Reference.encode(bytes), ("%d byte(s): same text and padding as the reference"):format(length))
    T.eq(Result.base64Decode(text), bytes, ("%d byte(s): the text decodes back"):format(length))
end

math.randomseed(20261122)
local randomMismatch
for round = 1, 300 do
    local length = round <= 200 and math.random(0, 64) or math.random(3000, 20000)
    local parts = {}
    for i = 1, length do parts[i] = string.char(math.random(0, 255)) end
    local bytes = table.concat(parts)
    local text = Result.base64Encode(bytes)
    if text ~= Reference.encode(bytes) or Result.base64Decode(text) ~= bytes then
        randomMismatch = length
        break
    end
end
T.eq(randomMismatch, nil, "300 random payloads (0 to 20 000 bytes, across the block size) match the reference")

local INVALID_INPUTS = {
    "not base64!", "Zg=", "=", "====", "Z===", "Zg=A", "=Zg=", "Zm9v=Zm9", "AA==AAAA", "Zm9v\n",
    " Zm9", "Zm9vYm-y", "Zm9vYm_y", "Zm9vYmE\0", "Zm9vYmE\255", ("A"):rep(4095) .. "!", ("A"):rep(4096) .. "AA=A",
    ("A"):rep(8191) .. "=" .. "AAAA",
}
for _, text in ipairs(INVALID_INPUTS) do
    T.eq(failure(Result.base64Decode, text), Reference.INVALID_BASE64,
        ("%q is refused with the same INVALID_BASE64 message"):format(#text > 24 and text:sub(-24) or text))
end
T.eq(failure(Reference.decode, "Zg=A"), Reference.INVALID_BASE64, "the reference refuses the same inputs")

local ACCEPTED_ODDITIES = { "", "Zh==", "Zm9=", "AAAA", ("/+"):rep(2048), ("A"):rep(4096) .. "AB==" }
for _, text in ipairs(ACCEPTED_ODDITIES) do
    T.check(decodesLikeReference(text), ("%q decodes like the reference (non-canonical tail bits kept)")
        :format(#text > 24 and text:sub(-24) or text))
end

local mutationMismatch
local valid = Reference.encode(ALL_BYTES .. "xy")
local candidates = { "=", "!", "A", "-", "\0", "+" }
for position = 1, #valid do
    for _, char in ipairs(candidates) do
        local text = valid:sub(1, position - 1) .. char .. valid:sub(position + 1)
        if not decodesLikeReference(text) then mutationMismatch = text break end
    end
    if mutationMismatch then break end
end
T.eq(mutationMismatch, nil, "every one-character mutation is accepted or refused exactly like the reference")

-- Same mutations on a text longer than two decode blocks (1024 characters each), around the
-- block edges, plus truncations there: where the block loop and the reference could part ways.
local LONG_BYTES = (ALL_BYTES):rep(7):sub(1, 1537)
local longValid = Reference.encode(LONG_BYTES)
local EDGE_WINDOWS = { { 1018, 1032 }, { 2042, #longValid } }
local edgeMismatch
for _, window in ipairs(EDGE_WINDOWS) do
    for position = window[1], window[2] do
        for _, char in ipairs(candidates) do
            local text = longValid:sub(1, position - 1) .. char .. longValid:sub(position + 1)
            if not decodesLikeReference(text) then edgeMismatch = position break end
        end
        if not edgeMismatch and not decodesLikeReference(longValid:sub(1, position)) then
            edgeMismatch = -position
        end
        if edgeMismatch then break end
    end
    if edgeMismatch then break end
end
T.eq(#longValid, 2052, "the edge payload spans more than two decode blocks")
T.eq(edgeMismatch, nil, "mutations and truncations at the 1024/2048 block edges behave like the reference")

local tagged = Result.binary(ALL_BYTES)
T.eq(tagged.__orvex_b64, Reference.encode(ALL_BYTES), "ORM.binary carries the same base64 text")
T.eq(next(tagged, (next(tagged))), nil, "the marker holds the base64 key only")
T.check(Result.isBinary(tagged), "the marker is registered as binary")

-- Guard against a return to a per-character codec. The bound is relative to the frozen reference
-- timed in the same run (about 5x slower on every machine measured), so a slow or busy runner
-- does not fail the suite while a regression to one sub per character still does.
local MIB = ("\0\1\2\253\254\255"):rep(1024 * 1024 // 6 + 1):sub(1, 1024 * 1024)
local MIB_TEXT = Result.base64Encode(MIB)
T.eq(Result.base64Decode(MIB_TEXT), MIB, "1 MiB survives a round trip")

local PERF_BYTES = MIB:sub(1, 256 * 1024)
local MAX_SHARE_OF_REFERENCE = 0.4

--- CPU time of one encode + decode of PERF_BYTES with the given functions, in seconds.
local function roundTripSeconds(encode, decode)
    local started = os.clock()
    decode(encode(PERF_BYTES))
    return os.clock() - started
end

local fastSeconds = math.min(roundTripSeconds(Result.base64Encode, Result.base64Decode),
    roundTripSeconds(Result.base64Encode, Result.base64Decode))
local referenceSeconds = roundTripSeconds(Reference.encode, Reference.decode)
T.check(fastSeconds < referenceSeconds * MAX_SHARE_OF_REFERENCE,
    ("256 KiB encode + decode under 40%% of the reference CPU time (%.1f ms vs %.1f ms)")
        :format(fastSeconds * 1000, referenceSeconds * 1000))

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
