-- core/shutdown.lua
-- ORM.onShutdown: callbacks run when txAdmin announces the server shutdown
-- (txAdmin:events:serverShuttingDown, raised by its resource `monitor` with `delay`, the
-- milliseconds before the process is killed). Each callback runs once, in its own thread, so
-- it may query the database. Nothing is refused or held back: other resources save on the
-- same event, and the order of handlers across resources is not guaranteed. Without txAdmin
-- the event never comes and nothing runs; nothing is guaranteed past `delay` either.
-- A callback registered after the announcement runs at once, with the time left before the
-- kill (a warning says so when none is left): a resource that registers late still saves.

local Helpers = OrvexHelpers or require("utils.helpers")
local Logger  = OrvexLogger or require("utils.logger")

local Shutdown = {}

local SHUTTING_DOWN_EVENT = "txAdmin:events:serverShuttingDown"
--- The txAdmin resource: any resource can raise the event with TriggerEvent.
local TXADMIN_RESOURCE = "monitor"
--- Default budget, and the ceiling of opts.budgetMs: this share of the announced delay, so the
--- warning about a callback still running shows before the process is killed.
local BUDGET_SHARE = 0.8

---@class OrvexShutdownRegistry
---@field _entries { fn: fun(info: OrvexShutdownInfo), budgetMs: integer|nil }[]
---@field _listening boolean
---@field _fired boolean
---@field _delayMs integer|nil delay of the announcement, once fired
---@field _firedAt number|nil GetGameTimer() at the announcement, once fired
local Registry = {}
Registry.__index = Registry

---@return boolean
local function raisedByTxAdmin()
    if type(GetInvokingResource) ~= "function" then return false end
    local ok, invoker = pcall(GetInvokingResource)
    return ok and invoker == TXADMIN_RESOURCE
end

---@return string|nil
local function currentResource()
    if type(GetCurrentResourceName) ~= "function" then return nil end
    local ok, name = pcall(GetCurrentResourceName)
    return ok and name or nil
end

---@param payload any
---@return integer|nil
local function announcedDelay(payload)
    local delay = type(payload) == "table" and payload.delay or nil
    if math.type(delay) == "float" and delay == math.floor(delay) then delay = math.tointeger(delay) end
    if math.type(delay) ~= "integer" or delay < 0 then return nil end
    return delay
end

--- opts.budgetMs, or 80 % of the delay, capped to 80 % of the delay: a budget at the
--- delay itself would arm the warning at the moment the process is killed.
---@param budgetMs integer|nil
---@param delayMs integer|nil
---@return integer|nil
local function effectiveBudget(budgetMs, delayMs)
    if not delayMs then return budgetMs end
    local ceiling = math.floor(delayMs * BUDGET_SHARE)
    return math.min(budgetMs or ceiling, ceiling)
end

---@return number|nil
local function nowMs()
    if type(GetGameTimer) ~= "function" then return nil end
    local ok, now = pcall(GetGameTimer)
    return ok and type(now) == "number" and now or nil
end

---@param entry { fn: fun(info: OrvexShutdownInfo), budgetMs: integer|nil }
---@param delayMs integer|nil
local function runEntry(entry, delayMs)
    local info = { delayMs = delayMs, budgetMs = effectiveBudget(entry.budgetMs, delayMs) }
    local done = false
    Citizen.CreateThread(function()
        local ok, err = pcall(entry.fn, info)
        done = true
        if not ok then
            Logger.error("[OrvexORM] ORM.onShutdown callback failed", { cause = tostring(err), resource = currentResource() })
        end
    end)
    -- A budget of 0 (txAdmin announced no delay) leaves no time to warn in.
    if not info.budgetMs or info.budgetMs <= 0 or type(SetTimeout) ~= "function" then return end
    SetTimeout(info.budgetMs, function()
        if done then return end
        Logger.warn("[OrvexORM] ORM.onShutdown callback still running after its budget", {
            budgetMs = info.budgetMs, delayMs = delayMs, resource = currentResource(),
        })
    end)
end

---@param payload any
function Registry:_onShuttingDown(payload)
    if self._fired or not raisedByTxAdmin() then return end
    self._fired = true
    local delayMs = announcedDelay(payload)
    self._delayMs, self._firedAt = delayMs, nowMs()
    for _, entry in ipairs(self._entries) do runEntry(entry, delayMs) end
end

--- A callback registered after the announcement: run at once with the delay left (the
--- announced one minus the time since, never below 0). With none left it still runs, since
--- the process may outlive the delay, and a warning says it came late.
---@param entry { fn: fun(info: OrvexShutdownInfo), budgetMs: integer|nil }
function Registry:_runLate(entry)
    local delayMs, now = self._delayMs, nowMs()
    if delayMs and self._firedAt and now then
        delayMs = math.max(0, delayMs - math.floor(now - self._firedAt))
    end
    if delayMs == 0 then
        Logger.warn("[OrvexORM] ORM.onShutdown callback registered after the shutdown announcement, "
            .. "with no time left before the kill: run anyway", { resource = currentResource() })
    end
    runEntry(entry, delayMs)
end

function Registry:_listen()
    if self._listening or type(AddEventHandler) ~= "function" then return end
    self._listening = true
    AddEventHandler(SHUTTING_DOWN_EVENT, function(payload) self:_onShuttingDown(payload) end)
end

--- Registers `fn`, run in its own thread when txAdmin announces the shutdown (at once when
--- the announcement already came).
---@param fn fun(info: OrvexShutdownInfo)
---@param opts? { budgetMs?: integer }
function Registry:add(fn, opts)
    Helpers.ensure(type(fn) == "function", "[OrvexORM] ORM.onShutdown: fn must be a function")
    Helpers.ensure(opts == nil or type(opts) == "table", "[OrvexORM] ORM.onShutdown: opts must be a table")
    local budgetMs = opts and opts.budgetMs
    Helpers.ensure(budgetMs == nil or (math.type(budgetMs) == "integer" and budgetMs > 0),
        "[OrvexORM] ORM.onShutdown: opts.budgetMs must be a positive integer (milliseconds)")
    local entry = { fn = fn, budgetMs = budgetMs }
    if self._fired then return self:_runLate(entry) end
    self._entries[#self._entries + 1] = entry
    self:_listen()
end

---@return OrvexShutdownRegistry
function Shutdown.new()
    return setmetatable({ _entries = {}, _listening = false, _fired = false }, Registry)
end

OrvexShutdown = Shutdown
return Shutdown
