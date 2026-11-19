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

local NONCE_FALLBACK_WARNING = "No /dev/urandom on this host: the CSP nonce is weaker on this host "
    .. "(math.random seeded from the clock and the token). The page has no HTML injection sink for "
    .. "database values, so the nonce is defense-in-depth only. The token itself stays secure."

local function hasSecureRandom()
    local source = io.open("/dev/urandom", "rb")
    if not source then return false end
    source:close()
    return true
end

local function foldBytes(text)
    local folded = 0
    for index = 1, #text do folded = (folded * 31 + text:byte(index)) % 0x7FFFFFFF end
    return folded
end

-- Hosts without /dev/urandom (Windows) get a math.random nonce, seeded once
-- per activation. Acceptable only for the nonce: the token never falls back.
local function prepareNonceSource(token)
    if hasSecureRandom() then return end
    math.randomseed(os.time() ~ math.floor(os.clock() * 1000000) ~ foldBytes(token))
    print("^3[OrvexORM Studio] " .. NONCE_FALLBACK_WARNING .. "^0")
end

local function weakRandomHex(byteCount)
    local bytes = {}
    for index = 1, byteCount do bytes[index] = string.char(math.random(0, 255)) end
    return toHex(table.concat(bytes))
end

---@return string nonce
local function generateNonce()
    return secureRandomHex(16) or weakRandomHex(16)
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
    generateNonce      = generateNonce,
    constantTimeEquals = constantTimeEquals,
}

OrvexStudioToken = Token
return Token
