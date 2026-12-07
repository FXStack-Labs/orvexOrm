-- lib/studio/token.lua
-- Studio session token (configured or random, strength checks), the CSP
-- nonce and the constant-time token comparison.

-- ─── Token strength ────────────────────────────────────────────────

local MIN_TOKEN_LENGTH = 32
local MIN_TOKEN_DISTINCT_CHARACTERS = 10
local MIN_TOKEN_ENTROPY_BITS = 128
local WEAK_TOKEN_MESSAGE = "orvex_studio_token is too weak: use at least 32 random characters "
    .. "(128 bits or more). Generate one with: openssl rand -hex 32"

local function distinctCharacterCount(text)
    local seen, count = {}, 0
    for character in text:gmatch(".") do
        if not seen[character] then
            seen[character] = true
            count = count + 1
        end
    end
    return count
end

-- A token is periodic when it repeats its own prefix of length k (k at most
-- half its length), a trailing partial copy included: "0123456789" x 4.
local function isPeriodic(token)
    for period = 1, #token // 2 do
        if token:sub(period + 1) == token:sub(1, #token - period) then return true end
    end
    return false
end

-- Upper bound of the entropy a token can carry: length * log2(alphabet used).
-- It rejects short, periodic or tiny-alphabet tokens; `openssl rand -hex 32`
-- (64 hex chars, ~256 bits) and `openssl rand -base64 32` pass comfortably.
local function isStrongToken(token)
    if #token < MIN_TOKEN_LENGTH or isPeriodic(token) then return false end
    local distinct = distinctCharacterCount(token)
    if distinct < MIN_TOKEN_DISTINCT_CHARACTERS then return false end
    return #token * math.log(distinct, 2) >= MIN_TOKEN_ENTROPY_BITS
end

---@return string|nil token the configured token, nil when none is configured
---@return string|nil err set when a token is configured but too weak
local function configuredToken()
    if type(GetConvar) ~= "function" then return nil end
    local token = GetConvar("orvex_studio_token", "")
    if token == "" then return nil end
    if not isStrongToken(token) then return nil, WEAK_TOKEN_MESSAGE end
    return token
end

-- ─── Randomness ────────────────────────────────────────────────────

local function toHex(bytes)
    return (bytes:gsub(".", function(byte) return ("%02x"):format(byte:byte()) end))
end

---@param byteCount integer
---@return string|nil hex nil when the system random source is unavailable
local function secureRandomHex(byteCount)
    local source = io.open("/dev/urandom", "rb")
    if not source then return nil end
    local bytes = source:read(byteCount)
    source:close()
    if not bytes or #bytes ~= byteCount then return nil end
    return toHex(bytes)
end

---@return string|nil token
---@return string|nil err why no token could be produced
local function generateToken()
    local provided, weakTokenError = configuredToken()
    if weakTokenError then return nil, weakTokenError end
    if provided then return provided end

    local token = secureRandomHex(32)
    if not token then
        return nil, "Secure randomness is unavailable. Set orvex_studio_token to a random token "
            .. "(generate one with: openssl rand -hex 32)."
    end
    return token
end

-- ─── CSP nonce ─────────────────────────────────────────────────────

local NONCE_BYTES = 16

-- Entropy pool filled from the bundled driver (node:crypto) on hosts without
-- /dev/urandom (Windows), so the nonce is strong there too (command.lua primes it
-- at activation). generateNonce consumes it synchronously; math.random is only the
-- last resort, when no secure source and no driver randomness are available.
local noncePool = ""

local function hasSecureRandom()
    local source = io.open("/dev/urandom", "rb")
    if not source then return false end
    source:close()
    return true
end

--- Whether the nonce needs the driver entropy pool: true when /dev/urandom is absent.
---@return boolean
local function needsEntropyPool()
    return not hasSecureRandom()
end

--- Appends secure random hex (from the driver) to the nonce pool; invalid input is ignored.
---@param hex string hex characters
local function fillNoncePool(hex)
    if type(hex) == "string" and hex:match("^%x+$") then noncePool = noncePool .. hex end
end

--- Whole bytes left in the pool (test helper).
---@return integer
local function noncePoolBytes()
    return #noncePool // 2
end

local function takeFromPool(byteCount)
    local need = byteCount * 2
    if #noncePool < need then return nil end
    local chunk = noncePool:sub(1, need)
    noncePool = noncePool:sub(need + 1)
    return chunk
end

local function foldBytes(text)
    local folded = 0
    for index = 1, #text do folded = (folded * 31 + text:byte(index)) % 0x7FFFFFFF end
    return folded
end

-- Seeds the last-resort nonce source (math.random) once per activation, from the clock
-- and the secret token. Used only when /dev/urandom is absent AND the driver cannot fill
-- the pool. The token itself never falls back to math.random.
local function prepareNonceSource(token)
    if hasSecureRandom() then return end
    math.randomseed(os.time() ~ math.floor(os.clock() * 1000000) ~ foldBytes(token))
end

local function weakRandomHex(byteCount)
    local bytes = {}
    for index = 1, byteCount do bytes[index] = string.char(math.random(0, 255)) end
    return toHex(table.concat(bytes))
end

---@return string nonce
local function generateNonce()
    return secureRandomHex(NONCE_BYTES) or takeFromPool(NONCE_BYTES) or weakRandomHex(NONCE_BYTES)
end

-- ─── Comparison ────────────────────────────────────────────────────

local function constantTimeEquals(left, right)
    if type(left) ~= "string" or type(right) ~= "string" then return false end
    local difference = #left ~ #right
    local length = math.max(#left, #right)
    for index = 1, length do
        difference = difference | ((left:byte(index) or 0) ~ (right:byte(index) or 0))
    end
    return difference == 0
end

---@class OrvexStudioTokenModule
local Token = {
    generate           = generateToken,
    prepareNonceSource = prepareNonceSource,
    needsEntropyPool   = needsEntropyPool,
    fillNoncePool      = fillNoncePool,
    generateNonce      = generateNonce,
    constantTimeEquals = constantTimeEquals,
    _noncePoolBytes    = noncePoolBytes,
}

OrvexStudioToken = Token
return Token
