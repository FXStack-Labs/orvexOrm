-- utils/profiler.lua
-- Scopes of the FiveM profiler (`profiler record`) around the ORM's synchronous work:
-- SQL compilation (`orvexorm:sql`), hydration of rows (`orvexorm:hydrate`) and the
-- cache (`orvexorm:cache`). A recorded profile then shows the ORM's share of a frame
-- next to the calling script's.
--
-- Only wrap code that never yields: a scope left open across a driver call (or a user
-- hook that may touch the database) would nest into whatever runs meanwhile. A scope is
-- always closed, an error included, then the error is raised again unchanged.
--
-- While the profiler is not recording, a wrapped call costs one os.time() and a
-- comparison: ProfilerIsRecording is read at most once per second of os.time(), so a
-- recording shows its scopes within a second of its start.

-- luacheck: read globals ProfilerEnterScope ProfilerExitScope ProfilerIsRecording

---@class OrvexProfiler
---@field SQL string scope of SQL compilation (builder and statements)
---@field HYDRATE string scope of row decoding and wrapping into instances
---@field CACHE string scope of cache keys, stores and invalidations
local Profiler = {
    SQL     = "orvexorm:sql",
    HYDRATE = "orvexorm:hydrate",
    CACHE   = "orvexorm:cache",
}

local os_time = os.time
local pcall = pcall
local error = error

local recording = false
local checkedAt = nil

--- The three natives exist on FXServer builds that have the profiler (apiset shared);
--- outside FXServer (tests, tools) they are missing and nothing is ever recorded.
---@return boolean
local function readRecording()
    if type(ProfilerIsRecording) ~= "function" or type(ProfilerEnterScope) ~= "function"
        or type(ProfilerExitScope) ~= "function" then
        return false
    end
    return ProfilerIsRecording() and true or false
end

---@return boolean
local function isRecording()
    local now = os_time()
    if now ~= checkedAt then
        checkedAt = now
        recording = readRecording()
    end
    return recording
end

--- Closes the scope `run` opened, then returns the results or raises the error again.
---@param ok boolean
---@return any ...
local function closeScope(ok, ...)
    ProfilerExitScope()
    if not ok then error((...), 0) end
    return ...
end

--- Calls `fn(...)` inside the profiler scope `scope` when the profiler records.
---@param scope string one of Profiler.SQL, Profiler.HYDRATE, Profiler.CACHE
---@param fn function must not yield
---@return any ...
function Profiler.run(scope, fn, ...)
    if not isRecording() then return fn(...) end
    ProfilerEnterScope(scope)
    return closeScope(pcall(fn, ...))
end

--- `fn`, run inside the profiler scope `scope` when the profiler records.
---@generic F: function
---@param scope string one of Profiler.SQL, Profiler.HYDRATE, Profiler.CACHE
---@param fn F must not yield
---@return F
function Profiler.wrap(scope, fn)
    return function(...)
        if not isRecording() then return fn(...) end
        ProfilerEnterScope(scope)
        return closeScope(pcall(fn, ...))
    end
end

--- Wraps every function of `functions` in place, under `scope`.
---@param scope string
---@param functions table<string, any>
---@return table<string, any> functions
function Profiler.wrapAll(scope, functions)
    for name, value in pairs(functions) do
        if type(value) == "function" then functions[name] = Profiler.wrap(scope, value) end
    end
    return functions
end

OrvexProfiler = Profiler
return Profiler
