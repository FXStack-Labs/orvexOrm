-- lib/studio/session.lua
-- The Studio session: whether it is active, its token and when it expires.
-- Resetting it also forgets the network allowlist and every rate limit.

local Limits  = OrvexStudioLimits or require("lib.studio.limits")
local Network = OrvexStudioNetwork or require("lib.studio.network")

local TOKEN_LIFETIME_SECONDS = 1800

local studioActive = false
local studioToken = nil
local studioTokenExpiresAt = 0

---@return boolean
local function isActive() return studioActive end

---@return string|nil token
local function token() return studioToken end

---@return boolean
local function hasExpired() return os.time() >= studioTokenExpiresAt end

-- Ends the session when a request finds its token expired.
local function expire()
    studioActive = false
    studioToken = nil
end

-- Expiry is only applied when a request arrives: a session nobody used
-- after its lifetime is still flagged active, but it is over.
local function isLive()
    return studioActive and os.time() < studioTokenExpiresAt
end

local function reset()
    studioActive = false
    studioToken = nil
    studioTokenExpiresAt = 0
    Network.reset()
    Limits.reset()
end

---@param newToken string
local function start(newToken)
    studioToken = newToken
    studioTokenExpiresAt = os.time() + TOKEN_LIFETIME_SECONDS
    studioActive = true
end

---@class OrvexStudioSessionModule
local Session = {
    isActive   = isActive,
    token      = token,
    hasExpired = hasExpired,
    expire     = expire,
    isLive     = isLive,
    reset      = reset,
    start      = start,
}

OrvexStudioSession = Session
return Session
