-- tests/benchmark_base64.lua
-- Micro-benchmark of the base64 codec of database/result.lua (ARGUS A-08), compared to the
-- frozen pre-rewrite codec of tests/support/base64_reference.lua. Not run in CI.
-- Run: docker run --rm -v "$(pwd)":/app -w /app nickblah/lua:5.4 lua tests/benchmark_base64.lua

package.path = "./?/init.lua;./?.lua;" .. package.path

local Result = require("database.result")
local Reference = require("tests.support.base64_reference")

local SIZES = { { "1 KiB", 1024 }, { "64 KiB", 64 * 1024 }, { "1 MiB", 1024 * 1024 }, { "4 MiB", 4 * 1024 * 1024 } }
local TARGET_SECONDS = 0.5

local function payload(size)
    math.randomseed(size)
    local chunk = {}
    for i = 1, 4096 do chunk[i] = string.char(math.random(0, 255)) end
    chunk = table.concat(chunk)
    return chunk:rep(size // #chunk + 1):sub(1, size)
end

--- Milliseconds of CPU time per call, averaged over enough calls to last TARGET_SECONDS.
local function measure(fn, input)
    fn(input)
    local runs, started = 0, os.clock()
    repeat
        fn(input)
        runs = runs + 1
    until os.clock() - started >= TARGET_SECONDS
    return (os.clock() - started) * 1000 / runs
end

print(("%-7s | %13s | %13s | %13s | %13s"):format("Size", "encode before", "encode after", "decode before",
    "decode after"))
for _, entry in ipairs(SIZES) do
    local label, size = entry[1], entry[2]
    local bytes = payload(size)
    local text = Result.base64Encode(bytes)
    assert(text == Reference.encode(bytes) and Result.base64Decode(text) == bytes, "codecs disagree")
    print(("%-7s | %10.3f ms | %10.3f ms | %10.3f ms | %10.3f ms"):format(label,
        measure(Reference.encode, bytes), measure(Result.base64Encode, bytes),
        measure(Reference.decode, text), measure(Result.base64Decode, text)))
end
