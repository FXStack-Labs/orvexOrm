-- lib/studio/db.lua
-- Database access of the Studio: the default adapter and its dialect (plan 2.0 J11,
-- ADR 0002), reads and writes through the ORM facade, the single-row write guard
-- (LIMIT 1 on MySQL; on PostgreSQL a transaction rolled back past one row, bounded in
-- time and one at a time so the game keeps its pool) and the mapping of driver errors to
-- Studio errors. A driver error reaches the browser as a Studio code, a generic message
-- and the driver's stable code (`reason`): never the server text (`dbMessage`, ADR 0010).

local Errors  = OrvexErrors or require("utils.errors")
local Adapter = OrvexAdapter or require("database.adapter")

---@class OrvexStudioDbModule
local Db = {}

--- Studio error code of each stable driver code; anything else is an INTERNAL_ERROR.
local STUDIO_CODES = {
    UNIQUE_VIOLATION = "CONFLICT", FOREIGN_KEY_VIOLATION = "CONFLICT",
    DEADLOCK = "CONFLICT", SERIALIZATION_FAILURE = "CONFLICT", LOCK_TIMEOUT = "CONFLICT",
    NOT_NULL_VIOLATION = "VALIDATION_ERROR", CHECK_VIOLATION = "VALIDATION_ERROR",
    DATA_TOO_LONG = "VALIDATION_ERROR", OUT_OF_RANGE = "VALIDATION_ERROR",
    INVALID_VALUE = "VALIDATION_ERROR", PARAMS_INVALID = "VALIDATION_ERROR",
    UNDEFINED_TABLE = "NOT_FOUND", UNDEFINED_COLUMN = "VALIDATION_ERROR",
    -- The SQL user lacks the rights (per-table grants): retrying cannot help.
    PERMISSION_DENIED = "FORBIDDEN",
    QUERY_TIMEOUT = "TIMEOUT", POOL_TIMEOUT = "TIMEOUT", DRIVER_UNRESPONSIVE = "TIMEOUT",
    CONNECT_FAILED = "SERVICE_UNAVAILABLE", CONNECT_TIMEOUT = "SERVICE_UNAVAILABLE",
    CONNECTION_LOST = "SERVICE_UNAVAILABLE", POOL_BUSY = "SERVICE_UNAVAILABLE",
    POOL_CLOSED = "SERVICE_UNAVAILABLE", DRIVER_NOT_LOADED = "SERVICE_UNAVAILABLE",
    AUTH_FAILED = "SERVICE_UNAVAILABLE", AUTH_UNSUPPORTED = "SERVICE_UNAVAILABLE",
    TLS_REQUIRED = "SERVICE_UNAVAILABLE", TLS_UNAVAILABLE = "SERVICE_UNAVAILABLE",
    TLS_CERT_INVALID = "SERVICE_UNAVAILABLE", CONFIG_MISSING = "SERVICE_UNAVAILABLE",
    CONFIG_INVALID = "SERVICE_UNAVAILABLE", RUNTIME_UNSUPPORTED = "SERVICE_UNAVAILABLE",
    -- Write sessions (PostgreSQL). Nothing was written, except after COMMIT_UNKNOWN: the
    -- write may have been applied, so it is a non-retryable CONFLICT (reload and check).
    TX_ABORTED = "SERVICE_UNAVAILABLE", SESSION_BUSY = "SERVICE_UNAVAILABLE",
    SESSION_NOT_FOUND = "SERVICE_UNAVAILABLE", SESSION_EXPIRED = "TIMEOUT", COMMIT_UNKNOWN = "CONFLICT",
}

local TOO_MANY_ROWS = "the write matched more than one row: rolled back"
--- Reason sent when a PostgreSQL write session is already open for the Studio.
local WRITE_BUSY = "STUDIO_WRITE_BUSY"
--- Bounds of a PostgreSQL write session: the statement waits for its row lock at most
--- STATEMENT_TIMEOUT_MS, the session lives at most SESSION_TIMEOUT_MS.
local STATEMENT_TIMEOUT_MS = 5000
local SESSION_TIMEOUT_MS = 10000

--- Whether a PostgreSQL write session of the Studio is open: at most one at a time, so
--- the Studio never holds more than one pool connection the game server needs.
local writeInFlight = false

-- ─── Errors ───────────────────────────────────────────────────────

--- A Studio error for anything a database call raised. The technical message (logged,
--- never sent) is the error's own text: for a driver error, its code and value-free
--- message (`__tostring`), not `dbMessage`.
---@param thrown any
---@return table appError
function Db.toAppError(thrown)
    if type(thrown) == "table" and thrown.isAppError then return thrown end
    local driverCode = type(thrown) == "table" and type(thrown.code) == "string" and thrown.code or nil
    local technical = driverCode and ("%s: %s"):format(driverCode, tostring(thrown.message)) or tostring(thrown)
    local appError = Errors.new(STUDIO_CODES[driverCode] or "INTERNAL_ERROR", technical)
    appError.reason = driverCode
    return appError
end

---@param fn function
---@return any
local function guarded(fn, ...)
    local ok, result = pcall(fn, ...)
    if ok then return result end
    error(Db.toAppError(result), 0)
end

-- ─── Adapter and dialect ──────────────────────────────────────────

---@return OrvexAdapter
function Db.adapter()
    return OrvexORM.getAdapter()
end

--- Dialect of the default adapter, with the server variant once the driver knows it
--- (MariaDB reads JSON columns from their json_valid() check).
---@return OrvexDialect
function Db.dialect()
    local adapter = Db.adapter()
    guarded(Adapter.ensureServerVariant, adapter)
    return adapter.dialect
end

-- ─── Query log ────────────────────────────────────────────────────

--- The query log the bundled driver keeps for the Studio: "start" (with its lifetime in ms),
--- "stop" or "read". nil when the default adapter's driver keeps none (a custom driver).
---@param command "start"|"stop"|"read"
---@param lifetimeMs? integer
---@return { active: boolean, capacity: integer, entries: table[] }|nil
function Db.queryLog(command, lifetimeMs)
    local found, adapter = pcall(Db.adapter)
    local driver = found and type(adapter) == "table" and adapter.driver or nil
    if type(driver) ~= "table" or type(driver.queryLog) ~= "function" then return nil end
    return guarded(driver.queryLog, driver, command, lifetimeMs)
end

-- ─── Statements ───────────────────────────────────────────────────

---@param sql string
---@param params? any[]
---@return table[] rows
function Db.rows(sql, params)
    return guarded(OrvexORM.raw, sql, params or {}) or {}
end

---@param sql string
---@param params? any[]
---@return table|nil row
function Db.firstRow(sql, params)
    return Db.rows(sql, params)[1]
end

--- An INSERT: its generated id (insertId, or the RETURNING column on PostgreSQL).
---@param sql string
---@param params any[]
---@return any
function Db.insert(sql, params)
    return guarded(OrvexORM.rawExec, sql, params)
end

--- One row at most, in an interactive transaction rolled back when more rows matched.
--- ORM.interactive raises a programming error or COMMIT_UNKNOWN, returns false otherwise.
---@return integer affectedRows
local function writeInSession(sql, params)
    local called, ok, result = pcall(OrvexORM.interactive, function(tx)
        local affected = tonumber(tx:query(sql, params, { timeoutMs = STATEMENT_TIMEOUT_MS }).affectedRows) or 0
        if affected > 1 then error(Errors.new("CONFLICT", TOO_MANY_ROWS), 0) end
        return affected
    end, { timeoutMs = SESSION_TIMEOUT_MS })
    if not called then error(Db.toAppError(ok), 0) end
    if not ok then error(Db.toAppError(result), 0) end
    return result
end

--- An UPDATE or DELETE that must touch one row at most. With LIMIT in UPDATE / DELETE
--- (MySQL) the statement carries it; otherwise (PostgreSQL) it runs in a transaction
--- that is rolled back when more than one row matched, one such session at a time.
---@param d OrvexDialect
---@param sql string without LIMIT
---@param params any[]
---@return integer affectedRows rows found (0 or 1)
function Db.writeOneRow(d, sql, params)
    if d.capabilities.updateDeleteLimit then
        return tonumber(guarded(OrvexORM.rawExec, sql .. " LIMIT 1", params)) or 0
    end
    if writeInFlight then
        local busy = Errors.new("SERVICE_UNAVAILABLE", "another Studio write is in progress")
        busy.reason = WRITE_BUSY
        error(busy, 0)
    end
    writeInFlight = true
    local ok, result = pcall(writeInSession, sql, params)
    writeInFlight = false
    if not ok then error(result, 0) end
    return result
end

OrvexStudioDb = Db
return Db
