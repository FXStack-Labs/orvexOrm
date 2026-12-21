-- database/driver_await.lua
-- Awaits an export of the driver resource under a watchdog (taken from the 1.x
-- database/mysql.lua, removed in 2.0): one timer, always armed for the earliest deadline,
-- settles the calls the driver never answers, and the stop of the driver resource settles
-- its pending calls at once and is counted (a restart voids what the old driver answered).

-- luacheck: read globals SetTimeout GetGameTimer AddEventHandler GetResourceState

---@class OrvexDriverAwait
local Await = {}

--- Settles an await abandoned by the watchdog; never a value an export returns.
local TIMED_OUT = {}
--- Settles an await abandoned because orvexorm stopped.
local RESOURCE_STOPPED = {}

---@type table<table, true> awaits not settled yet, each { resource, deadline?, settle }
local pendingAwaits = {}
--- Deadline the watchdog timer is armed for (nil: not armed). A sweep scheduled for a later
--- deadline that was replaced by an earlier one finds a newer generation and does nothing.
local armedAt
local watchdogGeneration = 0
local stopHandlerAdded = false
---@type table<string, integer> real stops of each resource seen since the first call
local stopCounts = {}

local function nowMs()
    if type(GetGameTimer) == "function" then return GetGameTimer() end
    return os.clock() * 1000
end

local sweepExpiredAwaits

--- Arms the single watchdog timer for `deadline`; an older, later timer becomes a no-op.
local function armWatchdog(deadline, now)
    watchdogGeneration = watchdogGeneration + 1
    armedAt = deadline
    local generation = watchdogGeneration
    SetTimeout(math.max(1, math.ceil(deadline - now)), function()
        if generation == watchdogGeneration then sweepExpiredAwaits() end
    end)
end

--- Settles the expired awaits, then re-arms for the earliest remaining deadline.
function sweepExpiredAwaits()
    local now = nowMs()
    local earliest
    for entry in pairs(pendingAwaits) do
        if entry.deadline and entry.deadline <= now then
            entry.settle(TIMED_OUT)
        elseif entry.deadline and (not earliest or entry.deadline < earliest) then
            earliest = entry.deadline
        end
    end
    armedAt = nil
    if earliest then armWatchdog(earliest, now) end
end

--- One timer for every await, always armed for the earliest deadline.
local function watchAwait(entry)
    pendingAwaits[entry] = true
    if not entry.deadline then return end
    if armedAt and armedAt <= entry.deadline then return end
    armWatchdog(entry.deadline, nowMs())
end

--- onResourceStop is a local event any resource can raise with TriggerEvent. FXServer raises
--- it with no invoking resource for a stop from the console, but under the name of the script
--- that called StopResource or ExecuteCommand("stop ..."). A failing native counts as FXServer.
---@return boolean
local function raisedByFxServer()
    if type(GetInvokingResource) ~= "function" then return true end
    local ok, invoker = pcall(GetInvokingResource)
    return not ok or invoker == nil or invoker == ""
end

--- Delays, from the stop event, at which a stop raised by a script is checked again.
local STOP_CHECKS_MS = { 0, 50, 250 }
---@type table<string, table> stops raised by a script, not confirmed yet, by resource
local suspectStops = {}

--- The resource state, nil when the native is missing or fails (the stop is then not confirmed).
---@param name string
---@return string|nil
local function resourceState(name)
    if type(GetResourceState) ~= "function" then return nil end
    local ok, state = pcall(GetResourceState, name)
    return ok and state or nil
end

--- A real stop: counted, and the calls waiting on that resource when it stopped are settled.
---@param name string
---@param entries table<table, true>
local function settleStopped(name, entries)
    stopCounts[name] = (stopCounts[name] or 0) + 1
    for entry in pairs(entries) do entry.settle(RESOURCE_STOPPED) end
end

---@param name string
---@return table<table, true>
local function awaitsOn(name)
    local entries = {}
    for entry in pairs(pendingAwaits) do
        if entry.resource == name then entries[entry] = true end
    end
    return entries
end

--- A stop raised by a script is real if the resource is no longer started a tick later, or if
--- it starts again (a restart); a TriggerEvent leaves it started and changes nothing. Only the
--- calls waiting at the stop are settled: the ones made to a restarted driver are not.
---@param name string
local function checkSuspectStop(name)
    if type(SetTimeout) ~= "function" then return end
    local suspect = { entries = awaitsOn(name) }
    suspectStops[name] = suspect
    for _, delayMs in ipairs(STOP_CHECKS_MS) do
        SetTimeout(delayMs, function()
            if suspectStops[name] ~= suspect then return end
            local state = resourceState(name)
            if state ~= nil and state ~= "started" and state ~= "starting" then
                suspectStops[name] = nil
                settleStopped(name, suspect.entries)
            elseif delayMs == STOP_CHECKS_MS[#STOP_CHECKS_MS] then
                suspectStops[name] = nil
            end
        end)
    end
end

--- A stopping driver resource never answers: release its waiting threads at once.
local function listenForStop()
    if stopHandlerAdded or type(AddEventHandler) ~= "function" then return end
    stopHandlerAdded = true
    AddEventHandler("onResourceStop", function(name)
        if raisedByFxServer() then
            suspectStops[name] = nil
            settleStopped(name, awaitsOn(name))
        else
            checkSuspectStop(name)
        end
    end)
    AddEventHandler("onResourceStart", function(name)
        local suspect = suspectStops[name]
        if not suspect then return end
        suspectStops[name] = nil
        settleStopped(name, suspect.entries)
    end)
end

---@param resource string
---@param name string export name
---@param args table packed arguments
local function invoke(resource, name, args)
    local driverExports = exports[resource]
    return driverExports[name](driverExports, table.unpack(args, 1, args.n))
end

--- Calls the export in its own thread and awaits it under the watchdog (0 = no deadline).
--- Returns { ok, value } from the export call, TIMED_OUT or RESOURCE_STOPPED.
---@param resource string
---@param name string export name
---@param args table packed arguments
---@param deadlineMs integer
---@return table
function Await.call(resource, name, args, deadlineMs)
    local p = promise.new()
    local entry, settled = { resource = resource }, false
    function entry.settle(outcome)
        if settled then return end
        settled = true
        pendingAwaits[entry] = nil
        p:resolve(outcome)
    end
    if deadlineMs > 0 and type(SetTimeout) == "function" then entry.deadline = nowMs() + deadlineMs end
    listenForStop()
    watchAwait(entry)
    Citizen.CreateThreadNow(function()
        local ok, value = pcall(invoke, resource, name, args)
        entry.settle({ ok = ok, value = value })
    end)
    return Citizen.Await(p)
end

--- Whether the running code can wait for an export that answers later (a promise): a
--- FiveM thread or handler, which runs as a coroutine that may yield. The test doubles,
--- whose exports answer at once, replace it (tests/support/fivem_mock.lua).
---@return boolean
function Await.canWait()
    return coroutine.isyieldable()
end

--- Real stops of `resource` seen so far (a TriggerEvent from another resource is not counted):
--- a change tells that the driver restarted since a value was read from it.
---@param resource string
---@return integer
function Await.stopCount(resource)
    return stopCounts[resource] or 0
end

Await.TIMED_OUT = TIMED_OUT
Await.RESOURCE_STOPPED = RESOURCE_STOPPED
Await.nowMs = nowMs

OrvexDriverAwait = Await
return Await
