-- database/adapter.lua

local Helpers = OrvexHelpers or require("utils.helpers")
local Dialect = OrvexDialect or require("database.dialect")
local Logger = OrvexLogger or require("utils.logger")

---@class OrvexAdapterOptions
---@field allowNonAtomicTransactions? boolean run transactions query by query when the driver has no :transaction()
---@field dialect? OrvexDialect|string SQL dialect; by default driver:dialectName(), or mysql for a custom driver without it

--- Every statement goes through one of the methods below, which log it (Logger.query, debug
--- mode only): callers never log a statement themselves.
---@class OrvexAdapter
---@field driver OrvexDriver
---@field allowNonAtomicTransactions boolean
---@field dialect OrvexDialect the only source of the SQL dialect (plan 2.0 §2.6)
local Adapter = {}
Adapter.__index = Adapter

local RUN_REQUIRED = "[OrvexORM] this driver has no :run(sql, params, opts): implement it to return an "
    .. "OrvexResult ({ rows, affectedRows, insertId, ... }), or use OrvexDriver.new()"

local NON_ATOMIC_REFUSED = "[OrvexORM] this driver has no :transaction(), so a transaction cannot be atomic. "
    .. "Implement driver:transaction(queries), or accept partial commits explicitly with "
    .. "Adapter.new(driver, { allowNonAtomicTransactions = true })"

---@param driver OrvexDriver
---@param opts? OrvexAdapterOptions
---@return OrvexAdapter
function Adapter.new(driver, opts)
    Helpers.ensure(driver, "Adapter requires a driver")
    Helpers.ensure(driver.execute, "Driver must implement :execute()")
    Helpers.ensure(driver.scalar, "Driver must implement :scalar()")
    local dialect = opts and opts.dialect
    return setmetatable({
        driver = driver,
        allowNonAtomicTransactions = (opts and opts.allowNonAtomicTransactions) == true,
        dialect = dialect ~= nil and Dialect.resolve(dialect) or Dialect.forDriver(driver),
    }, Adapter)
end

--- Records the server behind the driver (OrvexDriver:info(), read by ORM.ready): the
--- dialect then knows the engine and version its DDL depends on (MariaDB 10.4...).
---@param info { dialect: string, flavor?: string, serverVersion?: string }
function Adapter:useServer(info)
    local server = Dialect.forServer(info)
    Helpers.ensure(server.name == self.dialect.name, ("the adapter speaks %s but the server is %s")
        :format(self.dialect.name, server.name))
    self.dialect = server
end

--- Server info of the driver: the info cached by ORM.ready() (driver.serverInfo), else
--- info(). A pool whose first connection is not open yet reports no flavor: a ping opens
--- one, then info() is read again.
---@param driver table
---@return table|nil
local function serverInfo(driver)
    local info = driver.serverInfo or driver:info()
    if type(info) == "table" and info.flavor == nil and type(driver.ping) == "function" then
        driver:ping()
        info = driver:info()
    end
    return info
end

--- Gives `adapter` the server variant its SQL depends on (MariaDB < 10.5.2 DDL, JSON
--- columns read from their json_valid() check), once it is known. Adapters without
--- useServer, drivers without info() (custom drivers, doubles) and adapters that know it
--- are left as is; an info() without a flavor (no connection yet, no ping) leaves the
--- adapter as is too, so a variant without its engine is never installed. A plain
--- function, not a method: it also takes adapter doubles.
---@param adapter OrvexAdapter
function Adapter.ensureServerVariant(adapter)
    local driver, dialect = adapter.driver, adapter.dialect
    if type(adapter.useServer) ~= "function" or type(dialect) ~= "table" or dialect.flavor ~= nil then return end
    if type(driver) ~= "table" or type(driver.info) ~= "function" then return end
    local info = serverInfo(driver)
    if type(info) == "table" and info.dialect ~= nil and info.flavor ~= nil then adapter:useServer(info) end
end

--- Full result of one statement (OrvexDriver:run). A custom driver needs a :run() of
--- its own; execute() and scalar() alone keep their 1.x shapes but give no OrvexResult.
---@param query string
---@param params any[]
---@param opts? { columns?: boolean, insertIdColumn?: string, timeoutMs?: integer }
---@return OrvexResult
function Adapter:run(query, params, opts)
    Helpers.ensure(self.driver.run, RUN_REQUIRED)
    Logger.query(query, params)
    return self.driver:run(query, params, opts)
end

---@param query string
---@param params any[]
---@return table[]
function Adapter:execute(query, params)
    Logger.query(query, params)
    return self.driver:execute(query, params)
end

---@param query string
---@param params any[]
---@return any
function Adapter:scalar(query, params)
    Logger.query(query, params)
    return self.driver:scalar(query, params)
end

--- Delegates to driver:transaction(). A driver without it is refused unless the
--- adapter opts in with `allowNonAtomicTransactions = true`: the queries then run
--- one by one and are NOT atomic. A failing query does not roll back the ones
--- before it: the second result then reports that part of the batch was
--- committed, so the caller can drop what it cached for those tables.
---@param queries OrvexTransactionQuery[]
---@return boolean success
---@return boolean partiallyCommitted false on success or when nothing was committed
---@return string? cause the failing query index and driver error (OrvexDriver, non-atomic fallback)
function Adapter:transaction(queries)
    for _, q in ipairs(queries) do Logger.query(q.query, q.values) end
    if self.driver.transaction then
        local success, partiallyCommitted, cause = self.driver:transaction(queries)
        return success, partiallyCommitted == true, cause
    end
    if not self.allowNonAtomicTransactions then
        error(NON_ATOMIC_REFUSED, 2)
    end
    for index, q in ipairs(queries) do
        local ok, err = pcall(self.driver.scalar, self.driver, q.query, q.values)
        if not ok then
            return false, index > 1, string.format("query %d failed: %s", index, tostring(err))
        end
    end
    return true, false
end

OrvexAdapter = Adapter
return Adapter
