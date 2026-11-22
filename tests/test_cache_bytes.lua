-- tests/test_cache_bytes.lua
-- ARGUS A-20: the cache is bounded in bytes too (approximate size of the cached rows), not
-- only in entries and rows per entry, so varied large lists cannot hold hundreds of MB.
-- Run: docker run --rm -v "$(pwd)":/app -w /app nickblah/lua:5.4 lua tests/test_cache_bytes.lua

package.path = "./?/init.lua;./?.lua;" .. package.path

local T = require("tests.support.harness")
local Cache = require("utils.cache")

local MIB = 1024 * 1024

--- `count` rows of a few columns, each row about 200 bytes of payload.
local function rows(count, tag)
    local list = {}
    for i = 1, count do
        list[i] = { id = i, identifier = ("license:%s:%040d"):format(tag, i), name = ("player %d"):format(i),
            money = i * 10, job = "police", active = true }
    end
    return list
end

T.section("Approximate size")

local small, large = Cache.approxSize(rows(10, "a")), Cache.approxSize(rows(1000, "a"))
T.check(small > 10 * 100, "10 rows weigh more than their raw text")
T.check(large > 90 * small and large < 110 * small, "the size grows linearly with the rows")
T.eq(Cache.approxSize("abc"), Cache.approxSize("abd"), "same-length strings weigh the same")
T.check(Cache.approxSize("x") > 0, "a string has a size")
local cyclic = { 1 }
cyclic.self = cyclic
T.check(Cache.approxSize(cyclic) > 0, "a cyclic table is measured once, without looping")

T.section("Byte budget")

T.eq(Cache.DEFAULT_MAX_BYTES, 64 * MIB, "default budget: 64 MiB")
T.eq(Cache.new():stats().maxBytes, 64 * MIB, "stats() reports the budget")

local entrySize = Cache.approxSize(rows(1000, "k1"))
local cache = Cache.new({ maxBytes = entrySize * 3 + entrySize // 2, maxEntries = 1000, maxRows = 5000 })
for i = 1, 3 do cache:set("SELECT * FROM users WHERE k = " .. i, rows(1000, "k" .. i)) end
T.eq(cache:size(), 3, "three entries fit in the budget")
T.check(cache:stats().bytes >= 3 * entrySize * 0.9, "stats().bytes counts them")
local _, hit = cache:get("SELECT * FROM users WHERE k = 1")
T.check(hit, "entry 1 read again: it becomes the most recent")
cache:set("SELECT * FROM users WHERE k = 4", rows(1000, "k4"))
T.eq(cache:size(), 3, "a fourth entry evicts one to stay under the budget")
T.check(cache:stats().bytes <= cache:stats().maxBytes, "bytes stay under maxBytes")
local _, oneHit = cache:get("SELECT * FROM users WHERE k = 1")
local _, twoHit = cache:get("SELECT * FROM users WHERE k = 2")
T.check(oneHit and not twoHit, "the least recently used entry went first")

T.section("An entry larger than the budget")

local tiny = Cache.new({ maxBytes = 1024 })
tiny:set("SELECT * FROM users", rows(100, "big"))
T.eq(tiny:size(), 0, "is not cached")
T.eq(tiny:stats().bytes, 0, "and costs nothing")

T.section("Removal gives the bytes back")

local refund = Cache.new({ maxBytes = 64 * MIB })
refund:set("SELECT * FROM users", rows(100, "r"))
refund:set("SELECT * FROM jobs", rows(100, "j"))
refund:invalidateTable("users")
T.eq(refund:stats().bytes, Cache.approxSize(rows(100, "j")), "invalidateTable subtracts the entry")
refund:set("SELECT * FROM jobs", rows(10, "j"))
T.eq(refund:stats().bytes, Cache.approxSize(rows(10, "j")), "replacing a key subtracts the old value")
refund:flush()
T.eq(refund:stats().bytes, 0, "flush resets the count")

T.section("Real memory stays bounded (collectgarbage)")

collectgarbage("collect")
local before = collectgarbage("count")
local bounded = Cache.new({ maxBytes = 8 * MIB, maxEntries = 1000, maxRows = 5000 })
for i = 1, 60 do bounded:set("SELECT * FROM logs WHERE page = " .. i, rows(2000, "p" .. i)) end
collectgarbage("collect")
local grownKiB = collectgarbage("count") - before
T.check(bounded:size() < 60, "older pages were evicted")
T.check(grownKiB < 3 * 8 * 1024, ("Lua memory grew %.0f KiB for an 8 MiB budget (bound: 3x)"):format(grownKiB))

T.finish()
