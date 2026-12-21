---
sidebar_position: 1
title: "ORM Module: Main API — Lua ORM for FiveM"
sidebar_label: "ORM"
description: "Reference for the main OrvexORM module on FiveM: model, transaction, cache, migrations, raw SQL, introspection, connection, interactive transactions and the adapter in Lua."
---

# ORM

The main module. This is the entry point of the library.

```lua
-- OrvexORM is a global table, in orvexorm and in every resource
-- that includes server_script '@orvexorm/lib/import.lua'
print(OrvexORM.version)  -- version read from orvexorm's fxmanifest.lua
```

:::info[Async]
Every function that touches the database (`ready`, `ping`, `transaction`, `interactive`, `migrate`, `rollback`, `raw`, `rawExec`, `rawSingle`, `rawScalar`, `seed` depending on its content, `introspect`, `fromTable`) waits for the database's answer: call them from a thread, an event or a command. See [Async and threads](/docs/getting-started#async-and-threads). `model`, `enableCache`, `debug`, `setAdapter`, `getAdapter`, `dialect`, `serverInfo`, `stats`, `onShutdown`, `binary`, `migrations` and `schema` run no query.
:::

---

## `ORM.model(tableName, fields, opts?)`

Creates a new model linked to a database table.

### Parameters

| Parameter | Type | Required | Description |
|---|---|---|---|
| `tableName` | `string` | Yes | Name of the table |
| `fields` | `table` | Yes | Schema: `{ column = "type", ... }` |
| `opts` | `table` | No | Options (see below) |

### Options (`opts`)

| Option | Type | Default | Description |
|---|---|---|---|
| `primaryKey` | `string` | `"id"` | Name of the primary key column |
| `timestamps` | `boolean` | `false` | Fills `created_at` / `updated_at`; these columns are accepted even if they are not in `fields` |
| `softDelete` | `boolean` | `false` | `delete()` fills `deleted_at` instead of deleting; reads and class-level writes exclude those rows |
| `allowManagedColumns` | `boolean` | `false` | Allows `created_at` / `updated_at` in the data of `create`, `createMany`, `upsert`, `update` (otherwise an error). `deleted_at` is always refused |
| `hooks` | `table` | `nil` | One hook per event: `{ beforeCreate = fn, afterBulkUpdate = fn, ... }` (see [Hooks](/docs/api/model#hooks-lifecycle)) |
| `scopes` | `table` | `nil` | Reusable filters: `{ rich = function(b) b:where(...) end }`, callable as `User.rich()` |
| `relations` | `function` | `nil` | `function(M) M.hasMany(...) end`, run by `Model.applyRelations()` |
| `adapter` | `OrvexAdapter` | default adapter | Adapter of this model (another database, a test driver...) |
| `cache` | `OrvexCache` | global cache | Cache of this model only (see [Cache](/docs/guides/cache#one-cache-per-model)) |
| `invalidates` | `string[]` | `nil` | Other tables a write on this model can change (cascading foreign key, trigger): their cache is dropped with the model's (see [Cache](/docs/guides/cache#tables-changed-by-a-foreign-key)) |

### Available field types

| Type | Description |
|---|---|
| `"string"` | Text, compared without case on the three databases |
| `"exact_string"` | Text compared with its case (tokens, licenses, hashes) |
| `"number"` | Number |
| `"float"` | Decimal number |
| `"boolean"` | True/false |
| `"json"` | Lua table automatically converted to JSON |
| `"date"` | Date (`"2024-03-15"`) |
| `"datetime"` | Date and time (`"2024-03-15 14:30:00"`) |
| `"timestamp"` | Timestamp (`"2024-03-15 14:30:00"`) |
| `"auto"` | Automatic detection (table → JSON, JSON string → table) |

Any other type (a typo such as `"int"` or `"text"`) raises an error as soon as the model is defined: `[OrvexORM] Field 'x': unknown type 'int' (supported: string, exact_string, number, float, boolean, json, auto, date, datetime, timestamp)`.

`date`, `datetime` and `timestamp` fields are decoded whenever an instance is read (`pluck`, `min` and `max` return the driver's value as is): if the driver returns a number (epoch in milliseconds, or in seconds for a custom driver), the model turns it into a `"YYYY-MM-DD"` or `"YYYY-MM-DD HH:MM:SS"` string, in the server's local time, identical to the stored value. A string is kept as is. `created_at`, `updated_at` and `deleted_at` are decoded too. A value you read can therefore be written back as is.

One limit remains: a number between -10¹¹ and 10¹¹ is read as seconds. With the bundled driver, which always returns milliseconds, a date between 31 October 1966 and 3 March 1973 is therefore decoded wrong by the models: they turn it into another date. The raw value of `OrvexORM.raw`, `pluck`, `min` and `max` stays right.

### Return

`OrvexModel` — A model object with all CRUD methods, the query builder, and relations.

### Example

```lua
local User = OrvexORM.model("users", {
    identifier = "string",
    money      = "number",
    job        = "string",
    position   = "json",
    metadata   = "auto",
}, { primaryKey = "identifier" })
```

---

## `ORM.transaction(fn, adapter?)` / `ORM.transaction(adapter?)`

Creates a new transaction builder, or runs a transactional callback with auto-commit. Only `tx:*` methods are part of the transaction; read the [Transactions guide](/docs/guides/transactions) before writing a conditional operation (transfer, purchase).

### Callback mode (recommended)

```lua
local success = OrvexORM.transaction(function(tx)
    tx:insert("users", { identifier = "license:abc", money = 500 })
    tx:update("vehicles", { owner = "license:abc" }, { plate = "ABC123" })
end) -- auto-commit!
```

### Builder mode

```lua
local tx = OrvexORM.transaction()
tx:insert("users", { identifier = "license:abc", money = 500 })
tx:update("vehicles", { owner = "license:abc" }, { plate = "ABC123" })
local success = tx:commit()
```

### Parameters

| Parameter | Type | Required | Description |
|---|---|---|---|
| `fn` | `function` | No | Callback receiving the transaction builder. If given, auto-commit at the end. If it raises an error, nothing is sent and the error propagates. |
| `adapter` | `OrvexAdapter` | No | Custom adapter (the default one otherwise). In callback mode it is the **2nd** argument: `ORM.transaction(fn, adapter)`. |

### Return

- Callback mode: `boolean, boolean, string?, OrvexDbError?` — `success` (`true` if the transaction succeeded), `partiallyCommitted` (`true` if a failed non-atomic commit applied some of the queries), `cause` (why it failed, when the adapter knows it) and `err` (the typed error of the failing query, with the bundled driver or a custom driver that raises one, `allowNonAtomicTransactions` included). A failing query gives `false`; a database outage or a `COMMIT_UNKNOWN` raises a typed error (see [commit](/docs/guides/transactions#txcommit--boolean)).
- Builder mode: `OrvexTransaction` — A transaction object with the `insert`, `update`, `delete`, `upsert`, `addRaw`, `getQueries`, `commit` methods

After a successful commit, the global cache is invalidated for every table written.

---

## `ORM.interactive(fn, opts?)`

Opens a transaction on a reserved connection: `fn(tx)` reads, decides, then writes, and the `COMMIT` goes at the end of the function. Details, limits and examples: [Interactive transactions](/docs/guides/transactions#interactive-transactions).

```lua
local ok, result = OrvexORM.interactive(function(tx)
    local Accounts = tx:model(Account)
    local acc = Accounts.query():where("owner", id):lockForUpdate():first()
    if acc.balance < price then error("insufficient balance", 0) end
    Accounts.update({ balance = acc.balance - price }, { owner = id })
    return acc.balance - price
end, { timeoutMs = 5000 })
```

### Parameters

| Parameter | Type | Required | Description |
|---|---|---|---|
| `fn` | `function(tx)` | Yes | Transaction body. `tx:query(sql, params, opts)`, `tx:model(Model)`, `tx:isOpen()` |
| `opts.isolation` | `string` | No | `READ UNCOMMITTED`, `READ COMMITTED`, `REPEATABLE READ` or `SERIALIZABLE` |
| `opts.readOnly` | `boolean` | No | Refuses any write |
| `opts.timeoutMs` | `integer` | No | Longest duration, capped by `orvex_transaction_timeout` (30 s by default) |
| `opts.retries` | `integer` | No | 0 to 10, 0 by default. Runs `fn` again in a new session after a `DEADLOCK` or a `SERIALIZATION_FAILURE`, never after another error nor after one raised by a query `fn` runs outside `tx`. What `fn` does outside `tx`, writes included, is done again: see [Options](/docs/guides/transactions#options) |

### Return

`true` and the value returned by `fn` once committed, or `false` and the cause (Lua error or [typed error](/docs/guides/errors)) when nothing was written. A connection lost during the `COMMIT` **raises** `COMMIT_UNKNOWN`. A nested call, a missing `fn` or invalid options raise an error too.

---

## `ORM.ready(timeoutMs?)`

Waits until the database answers, checks that the driver speaks the dialect of the connection string, and keeps its info. Call it in a thread before the first migration. It raises a [typed error](/docs/guides/errors) when the database stays unreachable (`CONNECT_TIMEOUT`, `AUTH_FAILED`, `TLS_REQUIRED`, `CONFIG_INVALID`...).

```lua
CreateThread(function()
    local info = OrvexORM.ready()
    print(info.dialect, info.flavor, info.serverVersion, info.tls)
    OrvexORM.migrate()
end)
```

| Parameter | Type | Default | Description |
|---|---|---|---|
| `timeoutMs` | `number` | `orvex_boot_wait_ms` + 5 s | Longest wait, in milliseconds (rounded up to a whole one; must be finite) |

Returns `{ version, dialect, flavor, serverVersion, ready, tls, limits, game }`. `flavor` is `"mysql"`, `"mariadb"` or `"postgres"`. `game` is the `gamename` convar of the server: `"gta5"` on FiveM, `"rdr3"` on RedM. The default adapter then learns the real engine, which DDL needs (MariaDB before 10.5.2, for example).

---

## `ORM.dialect()`

Returns `"mysql"` (MySQL and MariaDB) or `"postgres"`, from the start of the connection string. No query is sent: usable at the top level of a script.

---

## `ORM.serverInfo()`

Returns the info kept by the last successful `ORM.ready()`, or `nil` when it has not succeeded yet.

---

## `ORM.stats()`

Returns the statistics of the default adapter's driver: pool, interactive transactions, counters, errors per code, latencies and database time per resource. The fields are listed in [Monitoring the driver](/docs/guides/connection#monitoring-the-driver). The answer is already there: no query, no wait, usable outside a thread.

```lua
local stats = OrvexORM.stats()
print(stats.pool.busy, stats.pool.waiting, stats.latency.queries.recent.p95Ms)
```

Neither SQL nor parameters appear in it. With an adapter installed by `ORM.setAdapter` whose driver has no `:stats()`, the call raises `[OrvexORM] ORM.stats(): the default adapter's driver has no :stats()`.

---

## `ORM.ping()`

Sends a round trip to the database on a pool connection (`COM_PING` on MySQL and MariaDB, a `Sync` message on PostgreSQL) and returns `{ latencyMs }`. It waits for the answer: call it from a thread.

```lua
CreateThread(function()
    local ok, result = pcall(OrvexORM.ping)
    if ok then
        print(("database answered in %.1f ms"):format(result.latencyMs))
    else
        print("database unreachable: " .. tostring(result.code))
    end
end)
```

When the database does not answer, it raises a typed error (`CONNECT_TIMEOUT`, `POOL_TIMEOUT`...), like any query: see [Errors](/docs/guides/errors). With an adapter whose driver has no `:ping()`, it raises `[OrvexORM] ORM.ping(): the default adapter's driver has no :ping()`.

---

## `ORM.onShutdown(fn, opts?)`

Runs `fn` when txAdmin announces that the server shuts down (`txAdmin:events:serverShuttingDown`), once, in its own thread: `fn` can query the database. Only the event raised by txAdmin's resource, `monitor`, counts; the same event raised by another resource runs nothing. Without txAdmin, `fn` never runs. The call itself runs no query and returns nothing.

```lua
OrvexORM.onShutdown(function(info)
    -- info.delayMs: time txAdmin gave before it kills the process
    -- info.budgetMs: time this callback should finish in
    savePlayers()
end, { budgetMs = 3000 })
```

| Option | Type | Description |
|---|---|---|
| `budgetMs` | `integer` | Time the callback should finish in, capped to 80 % of the announced delay so the warning shows before the kill. 80 % of the delay by default |

The ORM cannot stop a callback that runs late: when it still runs after its budget, a warning names the budget, the delay and the resource. A delay of 0 gives a budget of 0 and no warning. A callback registered after the announcement runs at once, in its own thread, with `info.delayMs` set to the time left before the kill and a budget taken from it; when no time is left, it still runs and a warning says it was registered too late. A callback that raises is logged with its cause and does not stop the others. Nothing is refused or held back during the delay, and nothing is guaranteed after it: save on the restart warnings rather than at the last second, see [Server shutdown with txAdmin](/docs/guides/connection#server-shutdown-with-txadmin).

---

## `ORM.binary(bytes)`

Wraps a byte string to write into a binary column (`BLOB`, `bytea`). Raw bytes do not cross the FiveM bridge intact: the value travels encoded and the driver decodes it. On read, a binary column comes back as a Lua string.

```lua
Avatar.create({ owner = id, image = OrvexORM.binary(pngBytes) })
OrvexORM.rawExec("UPDATE avatars SET image = ? WHERE owner = ?", { OrvexORM.binary(pngBytes), id })
```

Only a value created by `ORM.binary` in your resource is read as binary: a table of the same shape coming from a client is refused.

Encoding and decoding run in Lua, on the main thread: count about 40 ms per MiB on write and 55 ms per MiB on read. A 300 KiB avatar thus costs about 12 ms on write and 16 ms on every read; beyond a few MiB, keep the file out of the database and store only its path.

---

## `ORM.enableCache(opts?)`

Enables the global cache with an optional TTL. The global cache holds at most **1000 entries**; beyond that, the least recently read ones are evicted (LRU). A result of more than **5000 rows** is not cached. For other limits (`maxEntries`, `maxRows`), give a model its own cache (`opts.cache`, see [Cache](/docs/guides/cache#one-cache-per-model)).

### Parameters

| Option | Type | Default | Description |
|---|---|---|---|
| `ttl` | `number` | `60` | Time to live in seconds |

A `ttl` that is not a number (a string read with `GetConvar`, for example) raises `[OrvexORM] ORM.enableCache: ttl must be a number of seconds`.

The cache lives in the resource that enables it: with `lib/import.lua`, each resource has its own.

### Example

```lua
OrvexORM.enableCache({ ttl = 30 })
```

---

## `ORM.disableCache()`

Disables and clears the global cache.

```lua
OrvexORM.disableCache()
```

---

## `ORM.flushCache()`

Clears all cache entries without disabling it.

```lua
OrvexORM.flushCache()
```

---

## `ORM.cacheStats()`

Returns global cache statistics.

### Return

| Field | Type | Description |
|---|---|---|
| `hits` | `number` | Number of reads served from the cache |
| `misses` | `number` | Number of reads that queried the database |
| `hitRate` | `number` | Ratio hits / (hits + misses) |
| `entries` | `number` | Number of entries currently in the cache |
| `maxEntries` | `number` | Maximum cache size (1000 for the global cache) |

### Example

```lua
local stats = OrvexORM.cacheStats()
print(("Cache: %d hits, %d misses (%.0f%% hit rate), %d entries")
    :format(stats.hits, stats.misses, stats.hitRate * 100, stats.entries))
```

---

## `ORM.setAdapter(adapter)`

Replaces the default database adapter (used by models created **after** the call, transactions, `raw`, `rawExec` and migrations). An adapter is built with the global `OrvexAdapter` class, available in orvexorm and in every resource that uses `lib/import.lua`: `OrvexAdapter.new(driver, opts?)`.

```lua
-- A driver that logs every statement before passing it to the bundled driver
local inner = OrvexDriver.new()
local MyDriver = {}
MyDriver.__index = MyDriver

function MyDriver:execute(sql, params)   -- rows of a read
    print("[sql] " .. OrvexLogger.excerpt(sql)) -- 80 characters, passwords masked
    return inner:execute(sql, params)
end

function MyDriver:scalar(sql, params)    -- INSERT: inserted id; UPDATE / DELETE: matched rows
    return inner:scalar(sql, params)
end

function MyDriver:run(sql, params, opts) -- full result (rows, affectedRows, insertId)
    return inner:run(sql, params, opts)
end

function MyDriver:transaction(queries)   -- { { query = "...", values = {...} }, ... }
    return inner:transaction(queries)
end

function MyDriver:dialectName()          -- "mysql" or "postgres": the adapter's dialect
    return inner:dialectName()
end

OrvexORM.setAdapter(OrvexAdapter.new(setmetatable({}, MyDriver)))
```

### Driver contract

| Method | Required | Receives | Returns |
|---|---|---|---|
| `driver:execute(sql, params)` | Yes | query and parameter array | `table[]`: the rows (`{}` if none) |
| `driver:scalar(sql, params)` | Yes | write query | `INSERT`: the inserted id; `UPDATE`/`DELETE`: the affected row count (`number` or `{ affectedRows = n }`) |
| `driver:run(sql, params, opts)` | For `adapter:run()` | query, parameters, options (`insertIdColumn`, `timeoutMs`...) | `{ rows, affectedRows, changedRows, insertId }`; also used by model writes and migrations |
| `driver:transaction(queries)` | No | `{ { query, values }, ... }` | `boolean, boolean?, string?`: success, partial commit, cause |

Without `transaction`, the adapter **refuses** transactions: `OrvexORM.transaction`, `createMany` with several key sets and `createWith` raise an error (`this driver has no :transaction(), so a transaction cannot be atomic`). To accept a query-by-query, **non-atomic** run anyway, opt in explicitly:

```lua
OrvexORM.setAdapter(OrvexAdapter.new(setmetatable({}, MyDriver), {
    allowNonAtomicTransactions = true,  -- a failing query does not roll back the previous ones
}))
```

In this mode, a failure returns `false`. If queries already ran before the failure (partial commit), the transaction still invalidates the cache of every table it touches (the whole cache for a raw statement whose tables cannot be told): no read can serve a stale row. The database keeps those partial changes. Driver methods may *yield* (`Citizen.Await`).

The shipped driver is `OrvexDriver`: the default adapter is `OrvexAdapter.new(OrvexDriver.new())`, see [Connection and TLS](/docs/guides/connection). A custom driver whose statement may have been applied despite the error (timeout, unknown commit) must raise `OrvexDriver.newError("QUERY_TIMEOUT", message)` or `OrvexDriver.newError("COMMIT_UNKNOWN", message)`: with any other error, a failed migration releases its reservation. Without `dialectName`, and without `{ dialect = "postgres" }` passed to `OrvexAdapter.new`, the adapter speaks `mysql`: only `OrvexDriver` reads the connection string.

---

## `ORM.getAdapter()`

Returns the default adapter: the bundled driver's, or the one `ORM.setAdapter` put in its place. Its dialect is `adapter.dialect` (`quoteId`, `listTablesQuery`, `columnsQuery`...). The Studio uses it to speak the database's language. No query is sent.

Read the adapter and its dialect, never modify them. To replace the adapter, use [`ORM.setAdapter`](#ormsetadapteradapter).

```lua
local adapter = OrvexORM.getAdapter()
print(adapter.dialect.name) -- "mysql" or "postgres"
```

---

## `ORM.migrations(migrations)`

Registers a list of migrations to apply.

### Parameters

| Parameter | Type | Required | Description |
|---|---|---|---|
| `migrations` | `table[]` | Yes | List of migrations with `name`, `up`, `down` |

### Example

```lua
OrvexORM.migrations({
    {
        name = "myresource_001_create_users",
        up = function(schema)
            schema:create("users", function(t)
                t:primaryString("identifier", 60)
                t:integer("money")
                t:string("job")
            end)
        end,
        down = function(schema)
            schema:drop("users")
        end,
    },
})
```

---

## `ORM.migrate(adapter?)`

Runs all pending migrations, in order, in a new batch recorded under the name of the calling resource (`GetCurrentResourceName()`). A migration name is **unique across the whole database**: a name already recorded by another resource raises an error before anything runs. So prefix your names with your resource name (`"garage_001_create_vehicles"`). **On the first failing migration**, it is not recorded, the following ones are not run, and an error is raised: `[OrvexORM] Migration of migration '<name>' failed (N migration(s) applied before it): <driver error>`. A statement for which the driver returns `nil` counts as a failure. An applied migration whose tracking row cannot be written raises an error too.

### Parameters

| Parameter | Type | Required | Description |
|---|---|---|---|
| `adapter` | `OrvexAdapter` | No | Custom adapter (uses the default otherwise) |

### Return

`number` — The number of migrations applied.

### Example

```lua
CreateThread(function()
    local ok, result = pcall(OrvexORM.migrate)
    if ok then
        print(result .. " migration(s) applied")
    else
        print("^1Migration failed: " .. tostring(result) .. "^0")
    end
end)
```

:::caution[DDL is not transactional on MySQL and MariaDB]
MySQL and MariaDB commit each `CREATE` / `ALTER` immediately: if a migration has several statements and the 3rd one fails, the first 2 stay applied. Fix the database by hand or write single-statement migrations. On PostgreSQL, the statements of a migration go in a single transaction (see [Migrations](/docs/guides/migrations#when-a-migration-fails)).
:::

---

## `ORM.rollback(adapter?)`

Rolls back the last batch of migrations **of the calling resource** (newest first). Only migrations this resource registered (`OrvexORM.migrations`) and applied are rolled back: `rollback()` never touches another resource's migrations. If a `down` fails, its migration stays recorded and an error is raised, as with `migrate()`.

### Parameters

| Parameter | Type | Required | Description |
|---|---|---|---|
| `adapter` | `OrvexAdapter` | No | Custom adapter (uses the default otherwise) |

### Return

`number` — The number of migrations rolled back.

### Example

```lua
CreateThread(function()
    local count = OrvexORM.rollback()
    print(count .. " migration(s) rolled back")
end)
```

---

## `ORM.schema()`

Creates a standalone `OrvexSchemaBuilder`, the same object that a migration's `up(schema)` and `down(schema)` functions receive. Its methods (`create`, `table`, `drop`, `dropIfExists`, `raw`) run no query: they collect SQL statements, which `toSQL()` returns. Handy for reading a migration's SQL before applying it.

### Return

`OrvexSchemaBuilder` — The schema builder. `toSQL()` returns a copy of the statement list (`string[]`).

### Example

```lua
local schema = OrvexORM.schema()
schema:create("garages", function(t)
    t:id()
    t:string("name")
end)
schema:dropIfExists("old_garages")

for _, sql in ipairs(schema:toSQL()) do
    print(sql)  -- CREATE TABLE `garages` (...), then DROP TABLE IF EXISTS `old_garages`
end
```

---

## `ORM.raw(sql, params?)`

Runs a raw SQL query and returns the rows (`{}` if none) of a statement that produces some (`SELECT`, `INSERT ... RETURNING`), otherwise the write response (`affectedRows`, `insertId`, `changedRows`). The rows are plain tables, not instances. Dates stay in milliseconds there.

```lua
local rows = OrvexORM.raw("SELECT * FROM users WHERE money > ?", { 1000 })
```

If the query writes (`INSERT`, `UPDATE`, `DELETE`...), the global cache is invalidated for the written table, or flushed entirely when the table cannot be told (joins, complex subqueries). Leading comments of the query are skipped to find out.

`params` must be a table, and each value a string, a boolean or a finite number. Named parameters (`{ ["@id"] = 1 }`) are refused: write `?` and pass an array. A table or a function as a param raise `[OrvexORM] ORM.raw() param <n>: the value must be a string, number or boolean, got table`, and `OrvexORM.NULL` raises `[OrvexORM] ORM.raw() param <n>: ORM.NULL is only a write value; use whereNull() in a where, or write NULL in raw SQL`; `NaN` and infinity are refused with a `finite number` message. An array with a hole (`{ 1, nil, 3 }`) raises `[OrvexORM] ORM.raw(): the params array has a nil hole`. For a `NULL`, write it directly in the SQL (`SET job = NULL`). The same rules apply to `ORM.rawExec`, `tx:addRaw` and the raw methods of the query builder.

---

## `ORM.rawExec(sql, params?)`

Runs a raw SQL query (INSERT/UPDATE/DELETE) and returns the inserted id for an `INSERT`, the matched row count for an `UPDATE` / `DELETE`. Invalidates the global cache like `ORM.raw`.

On PostgreSQL, an `INSERT` only returns an id with `RETURNING`: `OrvexORM.rawExec("INSERT INTO logs (msg) VALUES (?) RETURNING id", { msg })` returns the first column of the row, and without `RETURNING` the call returns `nil`. Raw SQL is not translated from one database to another: see [Databases](/docs/guides/databases#raw-sql).

```lua
local affected = OrvexORM.rawExec("UPDATE users SET money = money + ? WHERE job = ?", { 100, "police" })
print(affected .. " officer(s) paid")
```

---

## `ORM.rawSingle(sql, params?)`

Runs a raw SQL query and returns its first row, or `nil` when it answers none. A write answers no row, so it returns `nil` too. The row is a plain table, as with `ORM.raw`: a `NULL` column is an absent key.

```lua
local user = OrvexORM.rawSingle("SELECT * FROM users WHERE identifier = ?", { identifier })
if user then print(user.name) end
```

Add a `LIMIT 1` when the query can match several rows: the database then sends only one. The params and the cache follow the rules of `ORM.raw`; an invalid param error names `ORM.rawSingle()`.

---

## `ORM.rawScalar(sql, params?)`

Runs a raw SQL query and returns the first column of its first row, in the order of the `SELECT`. Returns `nil` when there is no row or when the value is `NULL`.

```lua
local count = OrvexORM.rawScalar("SELECT COUNT(*) FROM users WHERE job = ?", { "police" })
local money = OrvexORM.rawScalar("SELECT money FROM users WHERE identifier = ?", { identifier })
```

The first column is read from the column names the driver returns. The bundled driver always returns them; an adapter installed by `ORM.setAdapter` (or the driver of an `Adapter.new`) needs a `:run()` that returns them, otherwise the call raises `[OrvexORM] ORM.rawScalar() needs :run() on the default adapter...` before sending anything or `[OrvexORM] ORM.rawScalar(): the driver did not return the column names...`. In that case, use `ORM.rawSingle` and read the column by name. The params and the cache follow the rules of `ORM.raw`.

The row is keyed by column name, so the first column needs a name of its own. In `SELECT a.id, b.id FROM a JOIN b ...` both columns are named `id` and the row keeps only one of the two values: the call then raises `[OrvexORM] ORM.rawScalar(): the first column "id" is not the only one with that name...`. Give it an alias: `SELECT a.id AS aid, b.id ...`.

Raw SQL is not translated from one database to another: see [Databases](/docs/guides/databases#raw-sql).

---

## `ORM.NULL`

Value to write to set a column to SQL `NULL`. A `nil` value disappears from the Lua table and is therefore never sent; `ORM.NULL` is sent.

```lua
User.update({ job = OrvexORM.NULL }, { identifier = "license:abc" })
-- UPDATE `users` SET `job` = NULL WHERE `identifier` = ?

player:update({ gang = OrvexORM.NULL })   -- player.gang is then nil
```

- Accepted in write data: `create`, `createMany`, `update`, `updateWhere`, `upsert`, `instance:update()`, `tx:insert`, `tx:update` and `tx:upsert`. It produces `NULL` in `VALUES` or `` `col` = NULL `` in `SET`, with no bound parameter, whatever the field type (`json` included).
- On the instance, the key becomes `nil`.
- **Refused in a `where`** (`ORM.NULL is only a write value; use whereNull() in a where, or write NULL in raw SQL` error): use `whereNull()` / `whereNotNull()`. Also refused in raw params (`ORM.raw`, `whereRaw`, `tx:addRaw`...) and on `deleted_at`.
- It is a unique read-only value: `OrvexORM.NULL.x = 1` raises `[OrvexORM] ORM.NULL is read-only`. `OrvexHelpers.isNull(value)` tells whether a value is `ORM.NULL`.

---

## `ORM.escapeLike(text)`

Escapes `!`, `%` and `_` by prefixing them with `!`, so that text typed by a player is matched literally in a `LIKE` pattern:

```lua
local search = "100%"
User.query():whereLike("name", "%" .. OrvexORM.escapeLike(search) .. "%"):get()
-- pattern: %100!%%  (the player's % is no longer a wildcard)
```

Returns a string. A non-string argument raises `[OrvexORM] escapeLike(): expected a string, got <type>`.

`whereLike` and `OrvexORM.op("LIKE")` declare `!` as the escape character (`ESCAPE '!'`), whatever the server's SQL mode. In a `whereRaw`, write it yourself: `whereRaw("name LIKE ? ESCAPE '!'", { pattern })`.

---

## `ORM.debug(enabled)`

Enables or disables debug mode. When enabled, all SQL queries are printed in the console.

```lua
OrvexORM.debug(true)   -- Enable SQL logs
OrvexORM.debug(false)  -- Disable logs
```

Each line holds the SQL and the number of parameters, never their values.

The `orvex_debug` convar wins over `ORM.debug()` whenever it is set: `true` turns debug mode on in every resource, `false` turns it off everywhere, and a comma-separated list (`set orvex_debug "esx_core,my_shop"`) turns it on in the listed resources only. Left empty (the default), each resource follows its own `ORM.debug()`. The ORM reads the convar at most once a second, so a change applies without a restart. See [the convars](/docs/guides/connection#the-convars).

---

## `OrvexLogger.setSink(sink)`

Sends the log lines of the ORM to a function instead of the console.

```lua
OrvexLogger.setSink(function(line, fields)
    if fields.level == "error" or fields.level == "warn" then
        print(line) -- or send it to your log service
    end
end)
```

- `line` is the JSON line the console would print.
- `fields` is the table that line encodes, with the same fields: `level`, `message`, `timestamp`, `service` and the context of the line (`sql`, `resource`, `durationMs`...). Passwords and tokens are already masked, and `dbMessage` is removed.

Each resource runs its own copy of the ORM: `setSink` only takes the lines of the resource that calls it. If the function raises an error, the line goes to the console. `OrvexLogger.setSink(nil)` sends the lines back to the console.

To collect the database errors of every resource in one place, listen to the [`orvexorm:error` event](/docs/guides/errors#error-event).

---

## `ORM.seed(fn)`

Runs a seed function to populate the database with initial data.

```lua
CreateThread(function()
    OrvexORM.seed(function(orm)
        local User = orm.model("users", { identifier = "string", money = "number" })
        User.create({ identifier = "license:admin", money = 99999 })
        User.create({ identifier = "license:test", money = 500 })
    end)
end)
```

---

## `ORM.introspect(tableName, adapter?)`

Analyzes an existing table and returns its field definitions and primary key. It reads `information_schema`, with the table name sent as a bound parameter, in the adapter's dialect (MySQL, MariaDB or PostgreSQL).

### Parameters

| Parameter | Type | Required | Description |
|---|---|---|---|
| `tableName` | `string` | Yes | Name of the table to analyze |
| `adapter` | `OrvexAdapter` | No | Custom adapter |

### Return

`table<string, OrvexFieldType>, string, OrvexIntrospection`: the detected fields, the primary key (its first column, `"id"` when there is none) and the details:

| Field | Description |
|---|---|
| `columns` | Normalized columns (`OrvexColumnInfo`: `name`, `rawType`, `type`, `nullable`, `default`, `primary`, `autoIncrement`…), in table order |
| `primaryKey` | Every primary key column, in the table's column order (not necessarily the key's) |
| `compositeKey` | `true` when the primary key has several columns |
| `caseSensitiveUnique` | PostgreSQL: text columns covered by a plain unique index (without `LOWER`). That index respects the letter case: these columns come back as `"exact_string"`, so that the model compares like the index. Always empty on MySQL and MariaDB, where the collation is enough |

### Type mapping

| Database type | OrvexORM type |
|---|---|
| `int`, `bigint`, `tinyint`, `smallint`, `mediumint`, `integer` | `"number"` |
| `float`, `double`, `decimal`, `real`, `numeric` | `"float"` |
| `varchar`, `char`, `text`, `enum`, `uuid`, `bytea`, `blob` | `"string"` |
| `varchar` with a binary collation (`utf8mb4_bin`), or under a plain unique index on PostgreSQL | `"exact_string"` |
| `tinyint(1)` (signed or not), `bit(1)`, `boolean` | `"boolean"` |
| `json`, `jsonb`, `LONGTEXT` with `json_valid()` (MariaDB) | `"json"` |
| `date` | `"date"` |
| `datetime`, `timestamp` without time zone (PostgreSQL) | `"datetime"` |
| `timestamp` (MySQL), `timestamptz` | `"timestamp"` |

Any other type (`time`, `year`…) becomes `"string"`.

### Example

```lua
local fields, pk, details = OrvexORM.introspect("users")
-- fields = { id = "number", name = "string", money = "number", ... }
-- pk = "id"
-- details.columns[1].rawType = "int(10) unsigned"

-- Create a model automatically
local User = OrvexORM.model("users", fields, { primaryKey = pk })
```

---

## `ORM.fromTable(tableName, opts?)`

Shortcut that combines `introspect()` and `model()`: analyzes the table and creates the model automatically.

```lua
local User = OrvexORM.fromTable("users")
-- Equivalent to:
-- local fields, pk = OrvexORM.introspect("users")
-- local User = OrvexORM.model("users", fields, { primaryKey = pk })
```

A table with a composite primary key is refused without `opts.primaryKey`: a model reads and writes its rows by one column.

---

## `ORM.unpack()`

Returns the most common functions to avoid repeating `OrvexORM.` everywhere.

### Return

`function, function, function, function` — `model`, `raw`, `migrate`, `transaction` (typed for LuaLS: each function keeps the signature of `OrvexORM.*`)

### Example

```lua
local model, raw, migrate, transaction = OrvexORM.unpack()

local User = model("users", { identifier = "string", money = "number" })

CreateThread(function()
    migrate()
    local rows = raw("SELECT * FROM logs")
end)
```
