---@meta
-- lib/types/orvexorm.d.lua
-- LuaLS definitions for the public OrvexORM API. Never loaded at runtime
-- (not listed in fxmanifest.lua): it only feeds auto-completion and type
-- checking. Point `workspace.library` of your resource's .luarc.json at the
-- orvexorm folder to use it.
--
-- Builder and Transaction methods are declared on their classes in
-- core/builder.lua (and core/builder/*.lua) and core/transaction.lua. The model
-- class is assembled at runtime by several modules (core/model/*.lua), which
-- LuaLS cannot follow, so its methods are declared here, like the public
-- methods of OrvexInstance (core/model/instance.lua defines them).

-- ─── Model options ─────────────────────────────────────────────────

--- Inline hooks given to `ORM.model(..., { hooks = { ... } })`: one function
--- per event. Instance hooks receive the instance; class-level (bulk) writes
--- receive the data and the where clause, as no instance is loaded.
---@class OrvexHookMap
---@field beforeCreate? fun(data: table<string, any>) create, createMany / createWith (per row), findOrCreate, updateOrCreate; may modify `data`
---@field afterCreate? fun(instance: OrvexInstance) create, findOrCreate, updateOrCreate
---@field afterBulkCreate? fun(rows: table[]) createMany, createWith (per hasOne / hasMany relation)
---@field beforeUpdate? fun(instance: OrvexInstance, data: table<string, any>) Instance:update, updateOrCreate; may modify `data`
---@field afterUpdate? fun(instance: OrvexInstance) Instance:update, updateOrCreate
---@field beforeDelete? fun(instance: OrvexInstance) Instance:delete, Instance:forceDelete
---@field afterDelete? fun(instance: OrvexInstance) Instance:delete, Instance:forceDelete
---@field beforeBulkUpdate? fun(data: table<string, any>, where: table<string, any>) Model.update, Model.updateWhere; may modify `data`
---@field afterBulkUpdate? fun(data: table<string, any>, where: table<string, any>, affected: integer) Model.update, Model.updateWhere
---@field beforeBulkDelete? fun(where: table<string, any>) Model.delete, Model.deleteWhere, Model.forceDelete
---@field afterBulkDelete? fun(where: table<string, any>, affected: integer) Model.delete, Model.deleteWhere, Model.forceDelete
---@field beforeUpsert? fun(data: table<string, any>) Model.upsert; may modify `data`
---@field afterUpsert? fun(data: table<string, any>) Model.upsert

---@alias OrvexHookEvent "beforeCreate"|"afterCreate"|"afterBulkCreate"|"beforeUpdate"|"afterUpdate"|"beforeDelete"|"afterDelete"|"beforeBulkUpdate"|"afterBulkUpdate"|"beforeBulkDelete"|"afterBulkDelete"|"beforeUpsert"|"afterUpsert"

--- Options of `Model.find` / `Model.findAll` / `Model.all`.
---@class OrvexFindOpts
---@field select? string[]|string column names (plain identifiers), or a comma-separated string; the primary key and the source keys of the included relations are always added
---@field include? string[] relation names to eager load (one query per batch of `OrvexBuilder.MAX_IN_VALUES` keys and per relation)

---@class OrvexPaginateResult
---@field data OrvexInstance[]
---@field total integer
---@field page integer
---@field perPage integer
---@field lastPage integer

---@class OrvexRelationCount
---@field instance OrvexInstance also carries the count in `_count_<relation>`
---@field count integer

-- ─── Operator markers ──────────────────────────────────────────────

--- Operator condition built by `OrvexORM.op` (alias `OrvexBuilder.op`). Only
--- markers built on the server are read as operators: a client table shaped
--- like `{ "LIKE", "%" }` never carries the marker's metatable.
---@class OrvexOpMarker
---@field operator OrvexWhereOperator upper-cased
---@field value any

---@class OrvexORM
---@field op fun(operator: OrvexWhereOperator, value: any): OrvexOpMarker `{ money = OrvexORM.op(">", 1000) }`; a nil value raises (use whereNull / ORM.op("IS", "NULL"))
---@field NULL OrvexNull write value that sets a column to SQL NULL; refused in a where (use whereNull)
---@field ready fun(timeoutMs?: integer): OrvexDriverInfo waits (in a thread) until the bundled driver reaches the database, checks the dialect and caches the info; raises an OrvexDbError (CONNECT_TIMEOUT, AUTH_FAILED, CONFIG_INVALID...)
--- `interactive`: interactive transaction on one pinned connection (in a thread). Returns true and fn's value
--- once committed, or false and the cause (OrvexDbError or Lua error) when nothing was written; raises
--- COMMIT_UNKNOWN when the outcome of the COMMIT is unknown. opts.retries runs fn again after a DEADLOCK
--- or a SERIALIZATION_FAILURE (0 by default).
---@field interactive fun(fn: fun(tx: OrvexInteractiveTx): any, opts?: OrvexInteractiveOpts): boolean, any
---@field dialect fun(): "mysql"|"postgres" dialect named by the connection string convar, without touching the database
---@field serverInfo fun(): OrvexDriverInfo|nil info cached by the last successful ORM.ready()
---@field stats fun(): table pool statistics of the default adapter's driver (pool, sessions, counters, errors, latency, resourceLatency...); answers at once, no thread needed; raises when a custom adapter's driver has no :stats()
---@field ping fun(): { latencyMs: number } round trip to the database on a pool connection (in a thread); raises an OrvexDbError when the database does not answer, or when a custom adapter's driver has no :ping()
--- `onShutdown`: runs fn once, in its own thread, when txAdmin (its resource `monitor`) announces the server
--- shutdown; never without txAdmin. info.budgetMs is opts.budgetMs capped to info.delayMs, 80 % of it by default.
--- A failing callback, or one still running after its budget, is logged. Runs no query itself.
---@field onShutdown fun(fn: fun(info: OrvexShutdownInfo), opts?: { budgetMs?: integer })
---@field rawSingle fun(sql: string, params?: any[]): table|nil first row of a raw statement (in a thread), nil without a row; bound `?` params only; a write invalidates the cache like ORM.raw
--- `rawScalar`: first column of the first row of a raw statement (in a thread), in the order of its SELECT;
--- nil without a row or for NULL. Needs an adapter whose :run() returns the column names (the bundled driver does).
---@field rawScalar fun(sql: string, params?: any[]): any
---@field getAdapter fun(): OrvexAdapter the default adapter (bundled driver, or the one ORM.setAdapter installed); its dialect is adapter.dialect
---@field binary fun(bytes: string): table binary value for a BLOB / bytea param (raw bytes do not survive the FiveM bridge); sent as base64 and decoded by the driver
---@field debug fun(enabled: boolean) debug mode of this resource (SQL lines, never the param values); the convar orvex_debug, when set, wins over it
---@field escapeLike fun(text: string): string escapes `!`, `%` and `_` (prefixing them with `!`, the escape character the builder declares) for a LIKE pattern: `whereLike("name", "%" .. ORM.escapeLike(search) .. "%")`; a non-string raises

---@class OrvexDriverInfo
---@field version string driver version (fxmanifest.lua)
---@field dialect "mysql"|"postgres"|nil
---@field flavor "mysql"|"mariadb"|"postgres"|nil engine behind the dialect, read at the handshake
---@field serverVersion string|nil
---@field ready boolean
---@field tls boolean|nil
---@field limits { acquireTimeoutMs: integer, queryTimeoutMs: integer, transactionTimeoutMs: integer }|nil effective timeouts of the driver (nil without a valid configuration)
---@field game string game of the server, from the convar gamename: "gta5" (FiveM) or "rdr3" (RedM)

---@class OrvexShutdownInfo
---@field delayMs integer|nil milliseconds txAdmin announced before it kills the process (nil when it gave none)
---@field budgetMs integer|nil time the callback should finish in (nil without delayMs nor opts.budgetMs)

---@class OrvexInteractiveOpts
---@field isolation? "READ UNCOMMITTED"|"READ COMMITTED"|"REPEATABLE READ"|"SERIALIZABLE" level of this transaction (default: orvex_transaction_isolation_level)
---@field readOnly? boolean refuse writes
---@field timeoutMs? integer hard limit, capped by orvex_transaction_timeout (30 s by default, 300 s at most); past it the driver rolls back
--- `retries`: 0 to 10, 0 by default. Times fn runs again, in a new session after a short random pause, when
--- the transaction failed on DEADLOCK or SERIALIZATION_FAILURE and the rollback is confirmed; never after
--- another error nor after COMMIT_UNKNOWN. What fn does outside the database (events, prints) is done again.
---@field retries? integer

--- The transaction given to `ORM.interactive(fn)`. Use it only inside fn and in the thread
--- that runs fn, one call at a time (a concurrent call answers SESSION_BUSY). After any
--- failing statement the transaction is aborted: every later statement raises TX_ABORTED.
---@class OrvexInteractiveTx
---@field query fun(self: OrvexInteractiveTx, sql: string, params?: any[], opts?: OrvexRunOptions): OrvexResult runs one statement in the transaction (bound params, never interpolate)
---@field model fun(self: OrvexInteractiveTx, model: OrvexModel): OrvexModel the model bound to the transaction (statements in the session, no cache reads, `query():lockForUpdate()` allowed); refuses a model of another adapter
---@field isOpen fun(self: OrvexInteractiveTx): boolean

--- Error raised by the bundled driver: `tostring(err)` is `"[OrvexORM] CODE: message"`.
--- Compare `err.code`, never the text. `dbMessage` is the raw server text: never show it to players.
---@class OrvexDbError
---@field code string stable code (UNIQUE_VIOLATION, QUERY_TIMEOUT, DRIVER_NOT_LOADED...)
---@field message string never contains a bound param; a QUERY_TIMEOUT message quotes the first 80 characters of the SQL, so an inline literal of raw SQL can appear (send only `code` to a client)
---@field dbMessage? string
---@field sqlState? string
---@field dbCode? integer
---@field constraint? string
---@field index? integer failing query of a batch, 1-based; for a PARAMS_INVALID outside a batch, the position of the refused param
---@field retryable boolean

--- Payload of the local server event `orvexorm:error`, raised for each statement that fails
--- with an OrvexDbError (set `orvex_error_events false` to stop it). It never holds the SQL,
--- a param, the message or dbMessage. Any server resource can raise the event: compare
--- `resource` with `GetInvokingResource()` in the handler.
---@class OrvexErrorEvent
---@field code string stable code of the error
---@field resource? string resource that sent the statement (GetCurrentResourceName)
---@field durationMs number wall time of the call, in ms
---@field retryable boolean

--- `OrvexLogger`: the log of this resource's copy of the ORM.
---@class OrvexLogger
--- `setSink`: sends this resource's log lines to `sink` instead of the console, as the JSON
--- line and the table of its fields (masked, no dbMessage); a sink that raises falls back to
--- the console; nil restores it.
---@field setSink fun(sink: fun(line: string, fields: table)|nil)
---@field excerpt fun(sql: string, maxChars?: integer): string first `maxChars` characters of `sql` (80 by default), whitespace collapsed, credential literals masked

-- ─── NULL sentinel ─────────────────────────────────────────────────

--- `OrvexORM.NULL` (also `OrvexHelpers.NULL`, tested with `OrvexHelpers.isNull`):
--- a unique read-only value. In write data (create, createMany, update,
--- updateWhere, upsert, Instance:update, tx:insert / tx:update / tx:upsert) it
--- writes a literal `NULL`, with no bound parameter, whatever the field type.
--- On an instance the key becomes nil. Refused in a where, in raw params
--- (`ORM.raw`, `whereRaw`, `tx:addRaw`...) and on `deleted_at`; assigning a
--- field of it raises `[OrvexORM] ORM.NULL is read-only`.
---@class OrvexNull

--- Value accepted in write data: a bindable scalar (string, boolean, finite
--- number), a table for json / auto fields, or `OrvexORM.NULL`. NaN and
--- infinity raise.
---@alias OrvexWriteValue string|number|boolean|table|OrvexNull

--- Table-form where: `{ column = value }` (equality) or
--- `{ column = ORM.op(operator, value) }`. Values must be strings, booleans or
--- finite numbers; a plain table (the old `{ operator, value }` form) raises.
---@alias OrvexWhere table<string, OrvexWhereValue>

--- Where of the class-level writes, findOrCreate and updateOrCreate: equality
--- only. An ORM.op marker, a table, NaN or infinity raises.
---@alias OrvexEqualityWhere table<string, string|number|boolean>

-- ─── Instance ──────────────────────────────────────────────────────

--- A row returned by a model: its columns are plain fields. A column named
--- like a method below (update, get, delete...) is read with getAttribute.
---@class OrvexInstance
---@field [string] any
---@field update fun(self: OrvexInstance, data: table<string, OrvexWriteValue>): integer matched rows
---@field delete fun(self: OrvexInstance): integer soft delete on a softDelete model
---@field forceDelete fun(self: OrvexInstance): integer
---@field restore fun(self: OrvexInstance): integer clears deleted_at on a softDelete model
---@field increment fun(self: OrvexInstance, column: string, amount?: number): integer amount defaults to 1
---@field decrement fun(self: OrvexInstance, column: string, amount?: number): integer amount defaults to 1
---@field get fun(self: OrvexInstance, name: string): OrvexInstance|OrvexInstance[]|nil loads a relation
---@field attach fun(self: OrvexInstance, name: string, related: OrvexInstance|table): boolean adds a belongsToMany pivot row
---@field detach fun(self: OrvexInstance, name: string, related: OrvexInstance|table): boolean removes a belongsToMany pivot row
---@field refresh fun(self: OrvexInstance): boolean reloads the columns; false when the row is gone
---@field getAttribute fun(self: OrvexInstance, name: string): any reads a column, including one named like an instance method
---@field toTable fun(self: OrvexInstance): table<string, any> plain copy of the columns, safe to json.encode or send to a client

-- ─── Model class ───────────────────────────────────────────────────
-- Write data maps columns to OrvexWriteValue. Write methods return the number of rows the driver reports as affected
-- (0: nothing matched). Misuse (missing where, invalid data) raises an error
-- located at the caller's line. On a softDelete model, class-level update,
-- increment / decrement and delete skip rows already deleted (deleted_at IS
-- NULL) unless the where names deleted_at. Write data may not set deleted_at,
-- nor created_at / updated_at unless the model sets allowManagedColumns.

---@class OrvexModel
---@field create fun(data: table<string, any>): OrvexInstance
---@field createMany fun(rows: table[]): boolean one multi-row INSERT (one per key set, in a transaction, when rows have different keys)
---@field createWith fun(data: table<string, any>): OrvexInstance creates the row and its nested hasOne / hasMany / belongsToMany rows; every relation-named key is a nested write, never pass unfiltered client data
---@field upsert fun(data: table<string, any>, opts?: { conflict?: string[] }): boolean insert, or update the row on conflict; target: the primary key or opts.conflict, never updated; revives a soft-deleted row
---@field find fun(where?: OrvexWhere, opts?: OrvexFindOpts): OrvexInstance|nil first matching row (LIMIT 1)
---@field findAll fun(where?: OrvexWhere, opts?: OrvexFindOpts): OrvexInstance[]
---@field all fun(opts?: OrvexFindOpts): OrvexInstance[]
---@field findOrFail fun(where: OrvexWhere, opts?: OrvexFindOpts): OrvexInstance raises when nothing matches
---@field findOrCreate fun(where: OrvexEqualityWhere, defaults?: table<string, any>): OrvexInstance, boolean instance, created; where is equality only
---@field updateOrCreate fun(where: OrvexEqualityWhere, data: table<string, any>): OrvexInstance, boolean instance, created; where is equality only
---@field update fun(data: table<string, any>, where: OrvexEqualityWhere): integer data first; affected rows
---@field updateWhere fun(where: OrvexEqualityWhere, data: table<string, any>): integer where first (alias of update); affected rows
---@field delete fun(where: OrvexEqualityWhere): integer soft delete when enabled; affected rows
---@field deleteWhere fun(where: OrvexEqualityWhere): integer alias of delete; affected rows
---@field forceDelete fun(where: OrvexEqualityWhere): integer always a real DELETE; affected rows
---@field restore fun(where: OrvexEqualityWhere): integer requires softDelete; only rows already deleted (deleted_at IS NOT NULL); affected rows
---@field increment fun(column: string, amount: number, where: OrvexEqualityWhere): integer amount required here (finite number); affected rows
---@field decrement fun(column: string, amount: number, where: OrvexEqualityWhere): integer amount required here (finite number); affected rows
---@field first fun(where?: OrvexWhere): OrvexInstance|nil
---@field exists fun(where?: OrvexWhere): boolean
---@field pluck fun(column: string, where?: OrvexWhere): any[]
---@field keyBy fun(column: string, where?: OrvexWhere): table<any, OrvexInstance> instances keyed by column; last row wins on a duplicate, a NULL key raises
---@field pluckKeyed fun(valueColumn: string, keyColumn: string, where?: OrvexWhere): table<any, any> valueColumn keyed by keyColumn; last row wins on a duplicate, a NULL key raises
---@field count fun(where?: OrvexWhere): integer where first
---@field sum fun(column: string, where?: OrvexWhere): number column first
---@field avg fun(column: string, where?: OrvexWhere): number column first
---@field min fun(column: string, where?: OrvexWhere): any column first; a canonical decimal string becomes a number, any other value ('0612', '0x1F', '1e5') is returned as is
---@field max fun(column: string, where?: OrvexWhere): any column first; same conversion as min
---@field query fun(): OrvexBuilder excludes soft-deleted rows when softDelete is on
---@field withTrashed fun(): OrvexBuilder
---@field onlyTrashed fun(): OrvexBuilder
---@field scope fun(name: string, fn: fun(builder: OrvexBuilder)) also installs `Model[name]()`
---@field scoped fun(name: string): OrvexBuilder
---@field whereHas fun(relationName: string, callback?: fun(builder: OrvexBuilder)): OrvexBuilder
---@field countByRelation fun(relationName: string, where?: OrvexWhere): OrvexRelationCount[]
---@field hasOne fun(name: string, relatedModel: OrvexModel, opts: OrvexHasOneOpts)
---@field hasMany fun(name: string, relatedModel: OrvexModel, opts: OrvexHasManyOpts)
---@field belongsTo fun(name: string, relatedModel: OrvexModel, opts: OrvexBelongsToOpts)
---@field belongsToMany fun(name: string, relatedModel: OrvexModel, opts: OrvexBelongsToManyOpts)
---@field applyRelations fun() runs the deferred `opts.relations` callback
---@field hook fun(event: OrvexHookEvent, fn: function)
---@field beforeCreate fun(fn: fun(data: table<string, any>))
---@field afterCreate fun(fn: fun(instance: OrvexInstance))
---@field afterBulkCreate fun(fn: fun(rows: table[]))
---@field beforeUpdate fun(fn: fun(instance: OrvexInstance, data: table<string, any>))
---@field afterUpdate fun(fn: fun(instance: OrvexInstance))
---@field beforeDelete fun(fn: fun(instance: OrvexInstance))
---@field afterDelete fun(fn: fun(instance: OrvexInstance))
---@field beforeBulkUpdate fun(fn: fun(data: table<string, any>, where: table<string, any>))
---@field afterBulkUpdate fun(fn: fun(data: table<string, any>, where: table<string, any>, affected: integer))
---@field beforeBulkDelete fun(fn: fun(where: table<string, any>))
---@field afterBulkDelete fun(fn: fun(where: table<string, any>, affected: integer))
---@field beforeUpsert fun(fn: fun(data: table<string, any>))
---@field afterUpsert fun(fn: fun(data: table<string, any>))
---@field flushCache fun() drops this model's table from its cache
---@field sync fun() CREATE TABLE IF NOT EXISTS from the schema (yields)
---@field [string] fun(...): OrvexBuilder scopes declared with `scope()` or `opts.scopes`

-- ─── Cache ─────────────────────────────────────────────────────────

---@class OrvexCacheOpts
---@field ttl? number seconds, default 60
---@field enabled? boolean default true for `OrvexCache.new`
---@field maxEntries? integer default 1000; least recently used entries are evicted
---@field maxRows? integer default 5000; a result with more rows is not cached
---@field maxBytes? integer default 64 MiB; approximate size of the cached rows (the keys, SQL and bound values, are not counted: maxEntries bounds them), least recently used evicted first
---@field sweepInterval? number seconds between purges of expired entries, default ttl (min 1)

---@class OrvexCacheStats
---@field hits integer
---@field misses integer
---@field hitRate number hits / (hits + misses)
---@field entries integer
---@field maxEntries integer
---@field bytes integer approximate size of the cached rows (keys not counted)
---@field maxBytes integer

-- ─── Driver contract ───────────────────────────────────────────────

---@class OrvexRunOptions
---@field columns? boolean also return the column names
---@field insertIdColumn? string column read back as insertId (RETURNING on PostgreSQL)
---@field timeoutMs? integer lower query timeout for this statement

--- What `OrvexAdapter.new(driver, opts?)` expects; `OrvexDriver.new()` (the bundled
--- driver, the default) implements it. Every method may yield: call them from a thread
--- (Citizen.CreateThread, event or command handler). In the non-atomic fallback, a
--- partial commit still invalidates the touched tables' cache. The bundled driver reads
--- the `orvex_query_timeout` convar (milliseconds, default 60000, 0 disables it): a
--- statement past it raises an OrvexDbError QUERY_TIMEOUT whose message is
--- `query timed out after N ms: <first 80 characters>`. `adapter:run` needs the
--- driver's `run`; model writes and migrations use it when the driver has one.
--- A custom driver whose statement may still have been applied when it fails (timeout,
--- unknown commit) must raise `OrvexDriver.newError("QUERY_TIMEOUT" | "COMMIT_UNKNOWN",
--- message)`: migrations keep their reservation only for these codes (and the bundled
--- driver's DRIVER_UNRESPONSIVE); any other error, a plain string included, counts as a
--- failure that wrote nothing.
---@class OrvexDriver
---@field execute fun(self: OrvexDriver, query: string, params: any[]): table[] rows of a statement that returns some (SELECT, RETURNING), else { affectedRows, insertId, changedRows }
---@field scalar fun(self: OrvexDriver, query: string, params: any[]): any insert id for INSERT (on PostgreSQL the first column of its RETURNING row, nil without), rows of a statement that returns some, else the affected rows
---@field run? fun(self: OrvexDriver, query: string, params: any[], opts?: OrvexRunOptions): OrvexResult full result; required by adapter:run, used by model writes and migrations when present
--- `transaction` is atomic and returns success, partiallyCommitted, the cause and the typed error (ADR 0010).
--- Without it the adapter refuses transactions unless created with `{ allowNonAtomicTransactions = true }`
--- (then one by one, NOT atomic).
---@field transaction? fun(self: OrvexDriver, queries: OrvexTransactionQuery[]): boolean, boolean?, string?, OrvexDbError?
---@field begin? fun(self: OrvexDriver, opts?: OrvexInteractiveOpts): string bundled driver: opens an interactive session, returns its id (ORM.interactive needs it)
---@field sessionQuery? fun(self: OrvexDriver, sessionId: string, query: string, params?: any[], opts?: OrvexRunOptions): OrvexResult bundled driver: one statement in the session
---@field commit? fun(self: OrvexDriver, sessionId: string): true bundled driver
---@field rollback? fun(self: OrvexDriver, sessionId: string): boolean bundled driver, idempotent: true when the session had already ended
---@field queryLog? fun(self: OrvexDriver, command: "start"|"stop"|"read", lifetimeMs?: integer): { active: boolean, capacity: integer, entries: table[] } bundled driver: the Studio query log, for the orvexorm resource only
