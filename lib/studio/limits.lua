-- lib/studio/limits.lua
-- Studio brute-force protection: the token lockout, the per-address request
-- rate window and the query-string token throttle, in bounded stores.

local Logger = OrvexLogger or require("utils.logger")

local MAX_FAILED_ATTEMPTS = 5
local LOCKOUT_SECONDS = 300
local REQUEST_WINDOW_SECONDS = 60
local MAX_REQUESTS_PER_WINDOW = 120
-- A query-string token is a guess no lockout counts (a cross-site page can
-- send one), so it gets its own, looser per-window budget.
local MAX_QUERY_TOKEN_FAILURES_PER_WINDOW = 20

local MAX_TRACKED_ADDRESSES = 2048

-- Both stores are keyed on the client host taken from req.address. FXServer
-- reports the TCP peer, so behind a same-host reverse proxy every client
-- shares 127.0.0.1: one lockout or rate window then applies to everyone.

---@type table<string, { count: integer, lockedUntil: number, lastFailureAt: number, lockoutReported: boolean|nil }>
local failedAttempts = {}
---@type table<string, { startedAt: number, count: integer }>
local requestWindows = {}
---@type table<string, { startedAt: number, count: integer }>
local queryTokenFailures = {}

-- ─── Bounded stores ────────────────────────────────────────────────

-- An eviction policy tells a bounded store which entries are dead and,
-- among live ones, which to drop first: active limits are dropped last.
local FAILED_ATTEMPTS_POLICY = {
    isExpired = function(entry, now) return entry.lockedUntil > 0 and now >= entry.lockedUntil end,
    evictionRank = function(entry, now)
        if entry.lockedUntil > now then return math.huge, entry.lockedUntil end
        return 0, entry.lastFailureAt
    end,
}

local function isWindowOver(window, now) return now - window.startedAt >= REQUEST_WINDOW_SECONDS end

---@param limit integer windows past this count are dropped last
local function windowPolicy(limit)
    return {
        isExpired = isWindowOver,
        evictionRank = function(window)
            if window.count > limit then return math.huge, window.startedAt end
            return 0, window.startedAt
        end,
    }
end

local REQUEST_WINDOWS_POLICY = windowPolicy(MAX_REQUESTS_PER_WINDOW)
local QUERY_TOKEN_FAILURES_POLICY = windowPolicy(MAX_QUERY_TOKEN_FAILURES_PER_WINDOW - 1)

local function countEntries(store)
    local count = 0
    for _ in pairs(store) do count = count + 1 end
    return count
end

local function pruneExpired(store, policy, now)
    for key, entry in pairs(store) do
        if policy.isExpired(entry, now) then store[key] = nil end
    end
end

local function evictLowestRanked(store, policy, now)
    local victim, victimTier, victimAge
    for key, entry in pairs(store) do
        local tier, age = policy.evictionRank(entry, now)
        if not victim or tier < victimTier or (tier == victimTier and age < victimAge) then
            victim, victimTier, victimAge = key, tier, age
        end
    end
    if victim then store[victim] = nil end
end

-- Keeps a store under MAX_TRACKED_ADDRESSES without ever clearing it
-- wholesale: expired entries go first, then the oldest inactive one, and an
-- active lockout or exceeded window only when nothing else is left.
local function boundedSet(store, policy, key, value)
    if store[key] == nil and countEntries(store) >= MAX_TRACKED_ADDRESSES then
        local now = os.time()
        pruneExpired(store, policy, now)
        if countEntries(store) >= MAX_TRACKED_ADDRESSES then evictLowestRanked(store, policy, now) end
    end
    store[key] = value
end

---@return integer count the events recorded for `address` in its current window, this one included
local function countInWindow(store, policy, address)
    local now = os.time()
    local window = store[address]
    if not window or isWindowOver(window, now) then
        boundedSet(store, policy, address, { startedAt = now, count = 1 })
        return 1
    end
    window.count = window.count + 1
    return window.count
end

-- ─── Token lockout ─────────────────────────────────────────────────

---@param address string
---@return boolean
local function isLockedOut(address)
    local entry = failedAttempts[address]
    if not entry then return false end
    if entry.lockedUntil > 0 and os.time() < entry.lockedUntil then
        return true
    end
    if entry.lockedUntil > 0 then
        failedAttempts[address] = nil
    end
    return false
end

---@param address string
local function registerFailure(address)
    local entry = failedAttempts[address] or { count = 0, lockedUntil = 0 }
    entry.count = entry.count + 1
    entry.lastFailureAt = os.time()
    if entry.count >= MAX_FAILED_ATTEMPTS then
        entry.lockedUntil = os.time() + LOCKOUT_SECONDS
        print(("^1[OrvexORM Studio] %s locked out after %d failed token attempts.^0"):format(address, entry.count))
    end
    boundedSet(failedAttempts, FAILED_ATTEMPTS_POLICY, address, entry)
end

---@param address string
local function clearFailures(address)
    failedAttempts[address] = nil
end

---@param address string
---@return boolean firstRejection true the first time a locked-out address is rejected
local function claimLockoutReport(address)
    local entry = failedAttempts[address]
    if not entry or entry.lockoutReported then return false end
    entry.lockoutReported = true
    return true
end

-- ─── Rate window and query-string throttle ─────────────────────────

---@param address string
---@return boolean exceeded
---@return boolean firstRejection true only for the first rejection of the window, so it is logged once
local function exceedsRequestLimit(address)
    local count = countInWindow(requestWindows, REQUEST_WINDOWS_POLICY, address)
    return count > MAX_REQUESTS_PER_WINDOW, count == MAX_REQUESTS_PER_WINDOW + 1
end

---@param address string
local function isQueryTokenThrottled(address)
    local window = queryTokenFailures[address]
    return window ~= nil and not isWindowOver(window, os.time())
        and window.count >= MAX_QUERY_TOKEN_FAILURES_PER_WINDOW
end

---@param address string
local function registerQueryTokenFailure(address)
    local count = countInWindow(queryTokenFailures, QUERY_TOKEN_FAILURES_POLICY, address)
    if count == MAX_QUERY_TOKEN_FAILURES_PER_WINDOW then
        Logger.warn("Studio request rejected", {
            errorCode = "RATE_LIMITED",
            technicalMessage = "Studio query-string token attempts throttled",
            address = address,
        })
    end
end

-- ─── Retry-After ───────────────────────────────────────────────────

-- Seconds until `until_` passes, at least 1: a 429 never says "retry now".
local function secondsUntil(until_)
    return math.max(1, until_ - os.time())
end

---@param address string
---@return integer seconds until the lockout of `address` ends
local function lockoutSecondsLeft(address)
    local entry = failedAttempts[address]
    return secondsUntil(entry and entry.lockedUntil or 0)
end

---@return integer seconds until the window of `address` in `store` reopens
local function windowSecondsLeft(store, address)
    local window = store[address]
    return secondsUntil(window and window.startedAt + REQUEST_WINDOW_SECONDS or 0)
end

---@param address string
---@return integer
local function requestWindowSecondsLeft(address) return windowSecondsLeft(requestWindows, address) end

---@param address string
---@return integer
local function queryTokenWindowSecondsLeft(address) return windowSecondsLeft(queryTokenFailures, address) end

-- Forgets every address: a new Studio session starts with clean limits.
local function reset()
    failedAttempts = {}
    requestWindows = {}
    queryTokenFailures = {}
end

---@class OrvexStudioLimitsModule
local Limits = {
    isLockedOut                 = isLockedOut,
    registerFailure             = registerFailure,
    clearFailures               = clearFailures,
    claimLockoutReport          = claimLockoutReport,
    exceedsRequestLimit         = exceedsRequestLimit,
    isQueryTokenThrottled       = isQueryTokenThrottled,
    registerQueryTokenFailure   = registerQueryTokenFailure,
    lockoutSecondsLeft          = lockoutSecondsLeft,
    requestWindowSecondsLeft    = requestWindowSecondsLeft,
    queryTokenWindowSecondsLeft = queryTokenWindowSecondsLeft,
    reset                       = reset,
}

OrvexStudioLimits = Limits
return Limits
