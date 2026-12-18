-- lib/studio/session.lua
-- The Studio session: whether it is active, its token and when it expires.
-- Resetting it also forgets the network allowlist and every rate limit. The driver keeps
-- its query log while a session runs: started with it, stopped when it ends or expires
-- (and by the driver itself after the token lifetime, should nobody stop it).

local Limits  = OrvexStudioLimits or require("lib.studio.limits")
local Network = OrvexStudioNetwork or require("lib.studio.network")
local Db      = OrvexStudioDb or require("lib.studio.db")

local TOKEN_LIFETIME_SECONDS = 1800

--- Best effort: a driver without a query log, or one that cannot answer, never keeps the
--- Studio from starting or stopping; GET /api/queries then tells the page.
local function queryLog(command, lifetimeMs)
    pcall(Db.queryLog, command, lifetimeMs)
end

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
    queryLog("stop")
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
    queryLog("stop")
end

---@param newToken string
local function start(newToken)
    studioToken = newToken
    studioTokenExpiresAt = os.time() + TOKEN_LIFETIME_SECONDS
    studioActive = true
    queryLog("start", TOKEN_LIFETIME_SECONDS * 1000)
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
