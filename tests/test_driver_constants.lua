-- tests/test_driver_constants.lua
-- The Lua facade of the driver (database/driver.lua, database/driver_session.lua) copies a
-- few values of the TypeScript driver to size its watchdog and check params before the
-- bridge. info() never reports some of them (batch factor, statement time of COMMIT and
-- ROLLBACK, cancel grace): a drift would make the watchdog release a call still running
-- (DRIVER_UNRESPONSIVE). Each copy is read in both sources and compared.
-- Run: sh scripts/lua-tests.sh tests/test_driver_constants.lua

package.path = "./?/init.lua;./?.lua;" .. package.path

local T = require("tests.support.harness")

local RUN_FROM_ROOT = "run the suite from the repository root"

local function readFile(path)
    local file = io.open(path, "rb")
    if not file then error(("cannot read %s: %s"):format(path, RUN_FROM_ROOT), 0) end
    local text = file:read("a")
    file:close()
    return text
end

--- The number `pattern` captures in `path` (digits with optional `_` separators), or nil.
---@param path string
---@param pattern string Lua pattern with one capture
---@return integer|nil
local function valueIn(path, pattern)
    local found = readFile(path):match(pattern)
    return found and math.tointeger(tonumber((found:gsub("_", "")))) or nil
end

local NUMBER = "([%d_]+)"

--- Lua copy, then its TypeScript source.
local COPIES = {
    { "database/driver.lua", "\nlocal MAX_PARAMS = " .. NUMBER,
        "driver/src/fivem/params.ts", "export const MAX_PARAMS = " .. NUMBER .. ";" },
    { "database/driver.lua", "\nlocal DEFAULT_QUERY_TIMEOUT_MS = " .. NUMBER,
        "driver/src/config/settings.ts", "\n  queryTimeoutMs: " .. NUMBER .. "," },
    { "database/driver.lua", "\nlocal BATCH_TIMEOUT_FACTOR = " .. NUMBER,
        "driver/src/batch.ts", "export const BATCH_TIMEOUT_FACTOR = " .. NUMBER .. ";" },
    { "database/driver.lua", "\nlocal ACQUIRE_TIMEOUT_MS = " .. NUMBER,
        "driver/src/config/options.ts", "\n  acquireTimeoutMs: " .. NUMBER .. "," },
    { "database/driver.lua", "\nlocal DEFAULT_BOOT_WAIT_MS = " .. NUMBER,
        "driver/src/config/settings.ts", "\n  bootWaitMs: " .. NUMBER .. "," },
    { "database/driver_session.lua", "\nlocal DEFAULT_TRANSACTION_TIMEOUT_MS = " .. NUMBER,
        "driver/src/config/settings.ts", "\n  transactionTimeoutMs: " .. NUMBER .. "," },
    { "database/driver_session.lua", "\nlocal STATEMENT_TIMEOUT_MS = " .. NUMBER,
        "driver/src/session/sessions.ts", "\nconst STATEMENT_TIMEOUT_MS = " .. NUMBER .. ";" },
    { "database/driver_session.lua", "\nlocal CANCEL_GRACE_MS = " .. NUMBER,
        "driver/src/protocol/command-cycle.ts", "export const DEFAULT_CANCEL_GRACE_MS = " .. NUMBER .. ";" },
}

T.section("Lua copies of the driver's values")

for _, copy in ipairs(COPIES) do
    local luaPath, luaPattern, tsPath, tsPattern = copy[1], copy[2], copy[3], copy[4]
    local name = luaPattern:match("local ([%u_]+)")
    local luaValue, tsValue = valueIn(luaPath, luaPattern), valueIn(tsPath, tsPattern)
    T.check(luaValue ~= nil, ("%s is found in %s"):format(name, luaPath))
    T.check(tsValue ~= nil, ("its source is found in %s"):format(tsPath))
    T.eq(luaValue, tsValue, ("%s (%s) equals %s"):format(name, luaPath, tsPath))
end

T.finish()
