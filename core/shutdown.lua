-- core/shutdown.lua
-- ORM.onShutdown: callbacks run when txAdmin announces the server shutdown
-- (txAdmin:events:serverShuttingDown, raised by its resource `monitor` with `delay`, the
-- milliseconds before the process is killed). Each callback runs once, in its own thread, so
-- it may query the database. Nothing is refused or held back: other resources save on the
-- same event, and the order of handlers across resources is not guaranteed. Without txAdmin
-- the event never comes and nothing runs; nothing is guaranteed past `delay` either.

local Helpers = OrvexHelpers or require("utils.helpers")
local Logger  = OrvexLogger or require("utils.logger")

local Shutdown = {}

local SHUTTING_DOWN_EVENT = "txAdmin:events:serverShuttingDown"
--- The txAdmin resource: any resource can raise the event with TriggerEvent.
local TXADMIN_RESOURCE = "monitor"
--- Default budget: this share of the announced delay, so the warning about a callback still
--- running shows before the process is killed.
local DEFAULT_BUDGET_SHARE = 0.8

---@class OrvexShutdownRegistry
---@field _entries { fn: fun(info: OrvexShutdownInfo), budgetMs: integer|nil }[]
---@field _listening boolean
---@field _fired boolean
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

---@param budgetMs integer|nil
---@param delayMs integer|nil
---@return integer|nil
local function effectiveBudget(budgetMs, delayMs)
    if not delayMs then return budgetMs end
    return math.min(budgetMs or math.floor(delayMs * DEFAULT_BUDGET_SHARE), delayMs)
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
    for _, entry in ipairs(self._entries) do runEntry(entry, delayMs) end
end

function Registry:_listen()
    if self._listening or type(AddEventHandler) ~= "function" then return end
    self._listening = true
    AddEventHandler(SHUTTING_DOWN_EVENT, function(payload) self:_onShuttingDown(payload) end)
end

--- Registers `fn`, run in its own thread when txAdmin announces the shutdown.
---@param fn fun(info: OrvexShutdownInfo)
---@param opts? { budgetMs?: integer }
function Registry:add(fn, opts)
    Helpers.ensure(type(fn) == "function", "[OrvexORM] ORM.onShutdown: fn must be a function")
    Helpers.ensure(opts == nil or type(opts) == "table", "[OrvexORM] ORM.onShutdown: opts must be a table")
    local budgetMs = opts and opts.budgetMs
    Helpers.ensure(budgetMs == nil or (math.type(budgetMs) == "integer" and budgetMs > 0),
        "[OrvexORM] ORM.onShutdown: opts.budgetMs must be a positive integer (milliseconds)")
    self._entries[#self._entries + 1] = { fn = fn, budgetMs = budgetMs }
    self:_listen()
end

---@return OrvexShutdownRegistry
function Shutdown.new()
    return setmetatable({ _entries = {}, _listening = false, _fired = false }, Registry)
end

OrvexShutdown = Shutdown
return Shutdown
