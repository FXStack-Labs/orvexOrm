-- tests/test_studio_nonce.lua
-- CSP nonce entropy: /dev/urandom when present, else the driver-filled pool
-- (node:crypto), with math.random only as a last resort. Hosts without
-- /dev/urandom (Windows) still get a strong nonce when the driver is reachable.
-- Run: sh scripts/lua-tests.sh tests/test_studio_nonce.lua

package.path = "./?/init.lua;./?.lua;" .. package.path

local T = require("tests.support.harness")

local realOpen = io.open

-- The suite replaces io.open to simulate a host with or without /dev/urandom.
-- luacheck: push ignore 122
-- Stub io.open so token.lua sees /dev/urandom as present or absent; other paths
-- pass through to the real io.open.
---@param available boolean
---@param byte? integer the byte /dev/urandom yields (deterministic), default 0xAB
local function stubUrandom(available, byte)
    byte = byte or 0xAB
    io.open = function(path, mode)
        if path == "/dev/urandom" then
            if not available then return nil end
            return {
                read = function(_, n) return string.char(byte):rep(n) end,
                close = function() end,
            }
        end
        return realOpen(path, mode)
    end
end

-- token.lua keeps the nonce pool as module state: reload it for each scenario.
local function freshToken()
    package.loaded["lib.studio.token"] = nil
    OrvexStudioToken = nil
    return require("lib.studio.token")
end

-- ─── /dev/urandom present ───────────────────────────────────────────
T.section("/dev/urandom present")
stubUrandom(true, 0xAB)
local Token = freshToken()
T.check(Token.needsEntropyPool() == false, "needsEntropyPool is false when /dev/urandom exists")
T.eq(Token.generateNonce(), ("ab"):rep(16), "generateNonce reads /dev/urandom (16 bytes)")
Token.fillNoncePool(("cd"):rep(16))
T.eq(Token.generateNonce(), ("ab"):rep(16), "generateNonce prefers /dev/urandom over the pool")
T.eq(Token._noncePoolBytes(), 16, "the pool is left intact when /dev/urandom works")

-- ─── /dev/urandom absent, driver pool filled ───────────────────────
T.section("no /dev/urandom, pool filled (node:crypto)")
stubUrandom(false)
Token = freshToken()
T.check(Token.needsEntropyPool() == true, "needsEntropyPool is true without /dev/urandom")
Token.fillNoncePool(("12"):rep(16) .. ("34"):rep(16)) -- 32 bytes = two nonces
T.eq(Token._noncePoolBytes(), 32, "fillNoncePool accumulates bytes")
T.eq(Token.generateNonce(), ("12"):rep(16), "generateNonce serves the pool (first nonce)")
T.eq(Token.generateNonce(), ("34"):rep(16), "generateNonce serves the pool (second nonce)")
T.eq(Token._noncePoolBytes(), 0, "the pool is consumed 16 bytes at a time")

-- ─── /dev/urandom absent, pool empty: last-resort fallback ─────────
T.section("no /dev/urandom, empty pool: last resort")
stubUrandom(false)
Token = freshToken()
Token.prepareNonceSource("f3a9c1d27b4e8f60a5d3c9e1b7f2046a8d5c3e9f1a7b6d4c2e0f8a9b3c5d7e1f")
local fallback = Token.generateNonce()
T.match(fallback, "^%x+$", "last-resort nonce is hex")
T.eq(#fallback, 32, "last-resort nonce is 16 bytes (32 hex chars)")

-- ─── fillNoncePool is defensive ────────────────────────────────────
T.section("fillNoncePool ignores invalid input")
stubUrandom(false)
Token = freshToken()
Token.fillNoncePool(nil)
Token.fillNoncePool(123)
Token.fillNoncePool("zz not hex")
T.eq(Token._noncePoolBytes(), 0, "non-string / non-hex chunks are ignored")

io.open = realOpen
-- luacheck: pop
T.finish()
