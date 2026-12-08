-- core/transaction.lua
-- Collects multiple queries and executes them atomically through the adapter.
-- Statements are written in the adapter's dialect. When given a cache, it records
-- the tables its queries write and invalidates them once the commit succeeds (or
-- partially commits).

local Query   = OrvexQuery or require("core.query")
local Logger  = OrvexLogger or require("utils.logger")
local Helpers = OrvexHelpers or require("utils.helpers")
local BoundValues = OrvexBoundValues or require("utils.bound_values")

---@class OrvexTransactionQuery
---@field query string
---@field values any[]

---@class OrvexTransaction
---@field private _adapter OrvexAdapter
---@field private _query OrvexBoundQuery statements of the adapter's dialect
---@field private _queries OrvexTransactionQuery[]
---@field private _cache? OrvexCache
---@field private _touched table<string, boolean> tables written by the queued queries
---@field private _touchesUnknown boolean a queued query writes tables that cannot be told
local Transaction = {}
Transaction.__index = Transaction

---@param adapter OrvexAdapter
---@param cache? OrvexCache invalidated after a successful (or partial) commit
---@return OrvexTransaction
function Transaction.new(adapter, cache)
    local self = setmetatable({}, Transaction)
    self._adapter = adapter
    self._query = Query.with(type(adapter) == "table" and adapter.dialect or nil)
    self._queries = {}
    self._cache = cache
    self._touched = {}
    self._touchesUnknown = false
    return self
end

--- Invalidates what `sql` may have written: its tables, or the whole
--- cache when they cannot be told. The statement is read with the rules of
--- `dialect` (`"ident"` and `$tag$` on PostgreSQL), the default one when nil.
---@param cache? OrvexCache
---@param sql string
---@param dialect? OrvexDialect
function Transaction.invalidateWritten(cache, sql, dialect)
    if not cache then return end
    local tables = Query.with(dialect).writtenTables(sql)
    if not tables then
        cache:flush()
        return
    end
    for _, name in ipairs(tables) do
        cache:invalidateTable(name)
    end
end

---@param self OrvexTransaction
---@param sql string
---@param tableName? string the table a statement generated here writes: no need to lex it
local function recordWrite(self, sql, tableName)
    if not self._cache then return end
    if tableName then
        self._touched[tableName] = true
        return
    end
    local tables = self._query.writtenTables(sql)
    if not tables then
        self._touchesUnknown = true
        return
    end
    for _, name in ipairs(tables) do
        self._touched[name] = true
    end
end

---@param self OrvexTransaction
local function invalidateTouched(self)
    if not self._cache then return end
    if self._touchesUnknown then
        self._cache:flush()
        return
    end
    for name in pairs(self._touched) do
        self._cache:invalidateTable(name)
    end
end

---@param self OrvexTransaction
---@param sql string
---@param params any[]
---@param tableName? string the table a statement generated here writes
---@return OrvexTransaction
local function queue(self, sql, params, tableName)
    self._queries[#self._queries + 1] = {
        query  = sql,
        values = params,
    }
    recordWrite(self, sql, tableName)
    return self
end

--- The statement is sent verbatim: NEVER interpolate user input into it.
--- Every param must be a string, boolean or finite number, without nil
--- holes (see `BoundValues.ensureBindableParams`).
---@param sql string
---@param params any[]
---@return OrvexTransaction
function Transaction:addRaw(sql, params)
    Helpers.ensure(type(sql) == "string", "[OrvexORM] tx:addRaw(sql, params): sql must be a string")
    return queue(self, sql, BoundValues.ensureBindableParams(params or {}, "tx:addRaw()"))
end

--- Queues a statement the library generated for `tableName` (Write.queueInsertGroups):
--- its params were checked when it was built and its table is known, so it is neither
--- checked nor lexed again (the driver still checks the params). Internal.
---@param sql string
---@param params any[]
---@param tableName string
---@return OrvexTransaction
function Transaction:_queueGenerated(sql, params, tableName)
    return queue(self, sql, params, tableName)
end

---@param tableName string
---@param data table<string, any>
---@return OrvexTransaction
function Transaction:insert(tableName, data)
    local q = self._query.insert(tableName, data)
    return queue(self, q.sql, q.params, tableName)
end

---@param tableName string
---@param data table<string, any>
---@param where table<string, any>
---@return OrvexTransaction
function Transaction:update(tableName, data, where)
    local q = self._query.update(tableName, data, where)
    return queue(self, q.sql, q.params, tableName)
end

---@param tableName string
---@param where table<string, any>
---@return OrvexTransaction
function Transaction:delete(tableName, where)
    local q = self._query.delete(tableName, where)
    return queue(self, q.sql, q.params, tableName)
end

--- Without a model there is no primary key to target: on PostgreSQL `opts.conflict`
--- names the conflict target and is required (ADR 0008); MySQL reacts to any unique
--- key, the target columns are then left out of the update.
---@param tableName string
---@param data table<string, any>
---@param opts? { conflict?: string[] }
---@return OrvexTransaction
function Transaction:upsert(tableName, data, opts)
    Helpers.ensure(opts == nil or type(opts) == "table", "tx:upsert(table, data, opts): opts must be a table")
    local q = self._query.upsert(tableName, data, nil, opts and opts.conflict)
    return queue(self, q.sql, q.params, tableName)
end

---@return OrvexTransactionQuery[]
function Transaction:getQueries()
    return self._queries
end

--- An atomic commit that failed changed nothing, so the cache is kept. The
--- adapter's non-atomic fallback may fail after committing some queries:
--- every table the transaction touches is then invalidated, so no stale
--- row can be served. A driver that raises may have committed before failing
--- (timeout, connection reset): the cache is invalidated before re-raising.
--- The adapter logs the queries when they are sent. A failure the adapter
--- explains (`cause`) is logged as a warning.
--- A successful commit empties the list, so a later commit() never writes the
--- same queries twice; a failed one keeps it, to be retried.
---@return boolean success
---@return boolean partiallyCommitted true when a failed commit still applied some queries
---@return string? cause why the commit failed, when the adapter tells it
---@return OrvexDbError? err the typed error of the failing statement (bundled driver)
function Transaction:commit()
    if #self._queries == 0 then
        return true, false
    end
    local ok, success, partiallyCommitted, cause, err = pcall(self._adapter.transaction, self._adapter, self._queries)
    if not ok then
        invalidateTouched(self)
        error(success, 0)
    end
    partiallyCommitted = partiallyCommitted == true
    if success or partiallyCommitted then invalidateTouched(self) end
    if success then
        self._queries, self._touched, self._touchesUnknown = {}, {}, false
    end
    if not success and cause then
        Logger.warn("[OrvexORM] transaction commit failed",
            { cause = tostring(cause), partiallyCommitted = partiallyCommitted })
    end
    return success, partiallyCommitted, cause, err
end

OrvexTransaction = Transaction
return Transaction
