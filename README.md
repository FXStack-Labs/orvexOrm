<div align="center">

**English** | [Français](README.fr.md)

# OrvexORM

**A Lua ORM for FiveM and RedM, easy to pick up and light at runtime.**

Zero SQL. Zero hassle. Just clean Lua.

[![Lua](https://img.shields.io/badge/Lua-5.4-blue?logo=lua&logoColor=white)](https://www.lua.org/)
[![FiveM](https://img.shields.io/badge/FiveM-Compatible-orange)](https://fivem.net/)
[![RedM](https://img.shields.io/badge/RedM-Compatible-red)](https://redm.net/)
[![License](https://img.shields.io/badge/License-MIT-green)](LICENSE)
[![MySQL](https://img.shields.io/badge/MySQL-8.0%2B-purple)](https://fxstack-labs.github.io/orvexOrm/docs/guides/databases)
[![MariaDB](https://img.shields.io/badge/MariaDB-10.4%2B-purple)](https://fxstack-labs.github.io/orvexOrm/docs/guides/databases)
[![PostgreSQL](https://img.shields.io/badge/PostgreSQL-14%2B-purple)](https://fxstack-labs.github.io/orvexOrm/docs/guides/databases)

[Documentation](https://fxstack-labs.github.io/orvexOrm/) | [GitHub](https://github.com/FXStack-Labs/orvexOrm) | [Installation](#installation) | [Examples](#quick-examples)

---

</div>

## Why OrvexORM?

```lua
-- Without ORM
MySQL.prepare("SELECT * FROM users WHERE identifier = ?", { id }, function(result)
    if result[1] then
        MySQL.prepare("UPDATE users SET money = ? WHERE identifier = ?", { 1000, id }, function() end)
    end
end)

-- With OrvexORM (inside a thread: event, command or Citizen.CreateThread)
local player = User.find({ identifier = id })
player:update({ money = 1000 })
```

| | Without ORM | With OrvexORM |
|---|---|---|
| Hand-written SQL | Yes | No |
| Risk of SQL errors | High | Reduced by parameterized queries |
| Type validation | No | Automatic |
| Relations between tables | Complex | 1 line |
| Performance | Up to you | Batched queries and loading |

---

## Installation

On FiveM and RedM servers alike, you need **FXServer 12913 or later** (Node 22 runtime) and a
**MySQL 8.0+**, **MariaDB 10.4+** or **PostgreSQL 14+** database. OrvexORM has its own driver:
oxmysql and mysql-async are no longer needed.

1. Download the `orvexorm-2.x.y.zip` file of a 2.x release from [GitHub Releases](https://github.com/FXStack-Labs/orvexOrm/releases). During the beta, that is the `2.0.0-rc.N` pre-release ("Pre-release" label): GitHub still marks 1.3.0 as "Latest", and 1.3.0 does not read `orvex_connection_string`.
2. Extract the `orvexorm` folder into your server's `resources/` folder.
3. Add to your `server.cfg`:

```cfg
set orvex_connection_string "mysql://user:password@127.0.0.1/fivem"   # or postgres://...
ensure orvexorm
```

> The start of the URL picks the database (`mysql://`, `mariadb://`, `postgres://`). Without
> `orvex_connection_string`, OrvexORM reads the `mysql_connection_string` you may already have for
> oxmysql. Write it with `set`, never `setr` or `sets`, which would make it public. A database that
> is not on the same machine (another container, local network, hosting provider) must accept TLS.
> Details: [Connection and TLS](https://fxstack-labs.github.io/orvexOrm/docs/guides/connection).
>
> Moving from 1.x to 2.0? Read the
> [migration guide](https://fxstack-labs.github.io/orvexOrm/docs/migration-2.0) first. Servers that
> cannot move to FXServer 12913 stay on the `v1.3.0` tag, documented separately:
> [1.3.0 documentation](https://fxstack-labs.github.io/orvexOrm/docs/1.3.0/introduction/).

4. In every resource that uses the ORM, load OrvexORM before your server scripts:

```lua
dependency 'orvexorm'
server_script '@orvexorm/lib/import.lua'

server_script 'server/**/*.lua'
```

`lib/import.lua` loads the ORM **into your resource**: `OrvexORM` is a real Lua table there, and
instances, query builders and `tx` keep their methods. Each resource therefore has its own
instance of the ORM, with its own cache, `debug` and adapter; the driver and its connection pool
stay in `orvexorm` and serve every resource. The old
`exports.orvexorm:lib()` still exists but **does not carry methods over**, because FiveM exports
lose metatables: stop using it.

### Good to know: calls wait for the database

Every ORM call waits for the database's answer (it *yields* the current coroutine). Call it
from an event handler, a command or a `Citizen.CreateThread`, never at the top level
of a script:

```lua
-- server/main.lua
local User = OrvexORM.model("users", { identifier = "string", money = "number" },
    { primaryKey = "identifier" })  -- OK: defining a model does not touch the database

CreateThread(function()
    OrvexORM.ready()                 -- waits until the database answers
    OrvexORM.migrate()               -- once, at startup
    print(User.count() .. " players")
end)
```

A query that fails raises an error with a stable code, the same on all three databases
(`UNIQUE_VIOLATION`, `QUERY_TIMEOUT`...). Catch it with `pcall` and compare
`OrvexDriver.errorCode(err)`, never the message text. See
[Error codes](https://fxstack-labs.github.io/orvexOrm/docs/guides/errors).

Outside a thread, the ORM raises an explicit error (`database calls yield and must run inside
Citizen.CreateThread...`). See [Async and threads](https://fxstack-labs.github.io/orvexOrm/docs/getting-started#async-and-threads).

---

## Quick examples

### Define a model

```lua
local User = OrvexORM.model("users", {
    identifier = "string",
    money      = "number",
    job        = "string",
    position   = "json",
    created_at = "datetime",
}, {
    primaryKey = "identifier",
    timestamps = true,
    softDelete = true,
    scopes = {
        rich = function(b) b:where("money", ">", 10000) end,
        cops = function(b) b:where("job", "police") end,
    },
})
```

### CRUD

```lua
-- Create
local player = User.create({ identifier = "license:abc", money = 500, job = "police" })

-- Read
local player = User.find({ identifier = "license:abc" })
local player = User.findOrFail({ identifier = "license:abc" })  -- error if not found
local cops   = User.findAll({ job = "police" })
local tous   = User.all()
local first  = User.first({ job = "police" })

-- Reload from the database
player:refresh()

-- Send to the client (clean table, without internal fields)
TriggerClientEvent("monScript:player", src, player:toTable())

-- Check
if User.exists({ identifier = "license:abc" }) then ... end

-- Update: writes return the number of affected rows
player:update({ money = 1000 })
player:increment("money", 500)
local n = User.update({ job = "medic" }, { identifier = "license:abc" })  -- data, then where
if n == 0 then print("no player updated") end

-- Delete
player:delete()
User.delete({ job = "unemployed" })
```

### Query Builder

```lua
-- Chainable, readable, powerful
local top10 = User.query()
    :where("job", "police")
    :where("money", ">", 1000)
    :whereNotIn("identifier", { "license:banned1", "license:banned2" })
    :orderByDesc("money")
    :limit(10)
    :get()

-- Operators in a conditions table: OrvexORM.op(operator, value)
local riches = User.findAll({ job = "police", money = OrvexORM.op(">", 10000) })

-- Automatic pagination
local page = User.query():where("job", "police"):paginate(2, 10)
-- page.data, page.total, page.page, page.lastPage

-- Scopes as methods
local riches = User.rich():orderByDesc("money"):get()

-- Aggregates
User.count({ job = "police" })
User.sum("money")
User.avg("money", { job = "medic" })

-- Extract a column
local jobs = User.pluck("job")

-- Process in batches (keyset: constant cost, even on a large table)
User.query():chunkById(100, function(players)
    for _, p in ipairs(players) do p:update({ money = 0 }) end
end, "identifier")

-- Raw SQL clause (always with parameters, never with concatenation!)
User.query():whereRaw("JSON_EXTRACT(position, '$.x') > ?", { 100 }):get()
```

### Cache

```lua
OrvexORM.enableCache({ ttl = 60 })  -- 60s read cache (1000 entries max, LRU)
-- invalidated on every write: models, transactions, OrvexORM.raw / rawExec

-- Monitor cache efficiency
local stats = OrvexORM.cacheStats()
print(("hits: %d, misses: %d, hit rate: %.0f%%"):format(stats.hits, stats.misses, stats.hitRate * 100))
```

### Relations

```lua
User.hasMany("vehicles", Vehicle, { foreignKey = "owner_id" })
User.hasOne("profile", Profile, { foreignKey = "user_id" })
Vehicle.belongsTo("owner", User, { foreignKey = "owner_id" })

local player   = User.find({ identifier = "license:abc" })
local vehicles = player:get("vehicles")
local profile  = player:get("profile")

-- Batched eager loading: a single query per relation, even for 1000 players
local players = User.findAll({ job = "police" }, { include = { "vehicles", "profile" } })
for _, p in ipairs(players) do
    print(p.identifier, #p.vehicles)  -- already loaded, no extra query
end

-- Create with relations
User.createWith({
    identifier = "license:new",
    money = 500,
    profile  = { bio = "Hello" },
    vehicles = {
        { plate = "ABC123", model = "sultan" },
        { plate = "XYZ789", model = "adder" },
    },
})
```

### Transactions

```lua
-- All queries are sent together, atomically
local ok = OrvexORM.transaction(function(tx)
    tx:insert("vehicles", { owner = id, model = "sultan", plate = plate })
    tx:delete("vehicle_orders", { plate = plate })
end)
```

Only the `tx:*` methods are part of the transaction: a `User.create` inside the callback runs
right away, outside of it. These methods also skip validation, JSON, timestamps and
hooks. A transaction can neither read nor check the number of affected rows between two queries.
To read then write in the same transaction, use an interactive transaction:

```lua
local ok, nouveauSolde = OrvexORM.interactive(function(tx)
    local Accounts = tx:model(Account)
    local acc = Accounts.query():where("owner", id):lockForUpdate():first()  -- locked row
    if acc.balance < prix then error("insufficient balance", 0) end           -- rollback
    Accounts.update({ balance = acc.balance - prix }, { owner = id })
    return acc.balance - prix
end)
```

It holds a reserved connection until the commit (30 s at most by default): keep it short. See the
[Transactions guide](https://fxstack-labs.github.io/orvexOrm/docs/guides/transactions).

### Migrations

```lua
OrvexORM.migrations({
    {
        name = "myresource_001_create_users",  -- unique name across the whole database: prefix it
        up = function(schema)
            schema:create("users", function(t)
                t:primaryString("identifier", 60)
                t:integer("money")
                t:string("job")
                t:json("position")
                t:date("birth_date")
                t:timestamps()
                t:softDeletes()
            end)
        end,
        down = function(schema)
            schema:drop("users")
        end,
    },
})

CreateThread(function()
    OrvexORM.migrate()  -- raises an error at the first failing migration
end)
```

---

## Available types

| Type | MySQL / MariaDB | PostgreSQL | Lua |
|---|---|---|---|
| `"string"` | `VARCHAR(255)` | `VARCHAR(255)` | `"text"`, compared case-insensitively |
| `"exact_string"` | `VARCHAR(255)` with `utf8mb4_bin` | `VARCHAR(255)` | `"text"`, compared case-sensitively (tokens, licenses) |
| `"number"` | `INT` | `INTEGER` | `42` |
| `"float"` | `DOUBLE` | `DOUBLE PRECISION` | `19.99` |
| `"boolean"` | `TINYINT(1)` | `BOOLEAN` | `true/false` |
| `"json"` | `JSON` | `JSONB` | `{ x = 1 }` (automatic encoding and decoding) |
| `"date"` | `DATE` | `DATE` | `"2024-03-15"` |
| `"datetime"` | `DATETIME` | `TIMESTAMP` | `"2024-03-15 14:30:00"` |
| `"timestamp"` | `TIMESTAMP` | `TIMESTAMPTZ` | `"2024-03-15 14:30:00"` |
| `"auto"` | `TEXT` | `TEXT` | table encoded as JSON, JSON string decoded on read |

To write to a binary column (`BLOB`, `bytea`), wrap the value with
`OrvexORM.binary(bytes)`; on read, you get a Lua string.

A key missing from the schema is rejected (`Unknown field 'x'`). The only exceptions, handled by the ORM:
`created_at` / `updated_at` (with `timestamps = true`) and `deleted_at` (with `softDelete = true`).

---

## Performance

Lua-side cost (excluding the round trip to the database), measured by `tests/benchmark.lua` on Lua 5.4 with a
simulated database, best time of five runs:

| Operation | 1.3.0 | 2.0 | Queries |
|---|---|---|---|
| `Model.find()` | 0.008 ms | 0.018 ms | 1 |
| `Model.create()` | 0.007 ms | 0.017 ms | 1 |
| `Model.update()` | 0.006 ms | 0.018 ms | 1 |
| `Model.delete()` | 0.004 ms | 0.013 ms | 1 |
| `Model.upsert()` | 0.006 ms | 0.020 ms | 1 |
| `Model.findAll()` 1000 rows | 1.35 ms | 1.38 ms | 1 |
| `findAll()` 1000 rows + `include` hasMany | 3.6 ms | 5.2 ms | 2 |
| Cache hit | 0.006 ms | 0.011 ms | 0 |
| Transaction (2 operations) | 0.015 ms | 0.065 ms | 1 batch |

2.0 adds about 0.01 ms per query on the Lua side: going through the bridge to the driver, checking
parameters, tracking written tables for the cache, the dialect. That is small next to a real round trip
to the database (0.3 to 1 ms locally). The number of round trips does not change: queries are
parameterized and relations load in batches (1 query per relation). Measure on your own workload.

---

## Full API

<details>
<summary><strong>Model (class)</strong></summary>

Writes (`update`, `delete`, `forceDelete`, `restore`, `increment`, `decrement`, and their
instance versions) return the **number of affected rows** (`0` = nothing changed).

| Method | Description |
|---|---|
| `Model.create(data)` | Insert a row |
| `Model.createMany(rows)` | Bulk insert |
| `Model.createWith(data)` | Insert with its relations |
| `Model.find(where?, opts?)` | Find one record (`LIMIT 1`, `opts.include` for relations) |
| `Model.findOrFail(where, opts?)` | Find, or raise an error |
| `Model.findAll(where?, opts?)` | Find all records (`opts.include` = batched eager loading) |
| `Model.all(opts?)` | All rows |
| `Model.first(where?)` | First result |
| `Model.exists(where)` | Exists? |
| `Model.pluck(col, where?)` | Extract a column |
| `Model.update(data, where)` | Update (**data first**) |
| `Model.updateWhere(where, data)` | Update (alias, **where first**) |
| `Model.upsert(data, opts?)` | Insert or update (`opts.conflict`: target columns) |
| `Model.delete(where)` | Delete |
| `Model.deleteWhere(where)` | Delete (alias) |
| `Model.forceDelete(where)` | Delete permanently |
| `Model.restore(where)` | Restore (soft delete) |
| `Model.increment(col, n, where)` | Increment (`n` required) |
| `Model.decrement(col, n, where)` | Decrement (`n` required) |
| `Model.findOrCreate(where, defaults)` | Find or create |
| `Model.updateOrCreate(where, data)` | Update or create |
| `Model.count(where?)` | Count (**where first**) |
| `Model.sum/avg/min/max(col, where?)` | Aggregates (**column first**) |
| `Model.query()` | Query builder |
| `Model.whereHas(rel, fn?)` | Filter by relation (`EXISTS`) |
| `Model.countByRelation(rel, where?)` | Count relations (1 query) |
| `Model.scope(name, fn)` | Define a scope |
| `Model.hook(event, fn)` | Add a hook (instance or bulk) |
| `Model.sync()` | Create the table |

</details>

<details>
<summary><strong>Instance</strong></summary>

| Method | Description |
|---|---|
| `instance:update(data)` | Update this row |
| `instance:delete()` | Delete this row |
| `instance:forceDelete()` | Delete permanently |
| `instance:restore()` | Restore |
| `instance:increment(col, n?)` | Increment (`n` = 1 by default) |
| `instance:decrement(col, n?)` | Decrement (`n` = 1 by default) |
| `instance:get(relation)` | Load a relation |
| `instance:attach(relation, inst)` | Link (pivot) |
| `instance:detach(relation, inst)` | Unlink (pivot) |
| `instance:toTable()` | Clean table (safe for `TriggerClientEvent` / `json.encode`) |
| `instance:refresh()` | Reload from the database |
| `instance:getAttribute(col)` | Read a column named like a method (`update`, `get`...) |

</details>

<details>
<summary><strong>Query Builder</strong></summary>

| Method | Description |
|---|---|
| `:where(field, value)` | Equality (shorthand) |
| `:where(field, op, value)` | With operator |
| `:where({ field = value })` | Table (equalities) |
| `:where({ field = OrvexORM.op(op, value) })` | Table with operator (a plain table raises an error) |
| `:orWhere(...)` | OR (grouped in parentheses after the model's constraints) |
| `:whereColumn(a, op?, b)` | Compare two columns |
| `:whereIn(col, values)` | IN |
| `:whereNotIn(col, values)` | NOT IN |
| `:whereInSub(col, subSQL, params?)` / `:whereNotInSub(...)` | IN / NOT IN on a subquery |
| `:whereBetween(col, min, max)` | BETWEEN |
| `:whereNotBetween(col, min, max)` | NOT BETWEEN |
| `:whereLike(col, pattern)` | LIKE |
| `:whereNull(col)` | IS NULL |
| `:whereNotNull(col)` | IS NOT NULL |
| `:whereExists(subSQL, params?)` | EXISTS (parameterized subquery) |
| `:whereRaw(clause, params?)` | Raw SQL clause (parameterized) |
| `:orderBy(col, dir?)` | Sort |
| `:orderByDesc(col)` | Sort DESC |
| `:orderByAsc(col)` | Sort ASC |
| `:latest(col?)` | Newest first |
| `:oldest(col?)` | Oldest first |
| `:limit(n)` | Limit |
| `:offset(n)` | Offset |
| `:select(cols)` | Columns |
| `:distinct()` | Distinct |
| `:leftJoin/innerJoin/rightJoin` | Joins |
| `:groupBy(cols)` | Group |
| `:having(clause, ...)` | Filter groups |
| `:get()` | Execute |
| `:first()` | First result |
| `:count()` | Count |
| `:sum/avg/min/max(col)` | Aggregates |
| `:pluck(col)` | Extract a column |
| `:exists()` | Exists? |
| `:paginate(page, perPage?)` | Pagination |
| `:chunk(size, fn)` | Process in batches (OFFSET) |
| `:chunkById(size, fn, col?)` | Process in batches (keyset, recommended) |
| `:toSQL()` | Show the SQL |

</details>

---

## OrvexORM Studio

A built-in web interface to browse and manage your database. **No dependencies, 100% Lua.**

In the txAdmin console:
```
orvexstudio
```

The Studio generates a secret token, or uses `orvex_studio_token` (required on Windows). A token that is too weak blocks startup: generate it with `openssl rand -hex 32`. The access URL is then displayed:
```
http://localhost:30120/orvexorm/?token=a1b2c3d4...
```

- List of all tables with their schema
- Browse, filter and sort data
- Add, edit and delete rows
- **Loopback only by default** (`127.0.0.1`, `::1`): other addresses get a `404`
- Token in the URL accepted only on the first load, then sent in the `X-Studio-Token` header
- Anti-bruteforce lockout (5 failures = IP blocked for 5 min), 120 requests/min per address, body limited to 1 MiB
- Filtering and lockout apply to the TCP address: behind a reverse proxy on the same machine, everyone is `127.0.0.1`
- In-memory session limited to 30 minutes, no persistent cookie
- Works on MySQL, MariaDB and PostgreSQL, through the same driver as the ORM

From your PC, use an **SSH tunnel** rather than opening the Studio to the network: traffic travels over plain HTTP.

```bash
ssh -L 30120:127.0.0.1:30120 user@your-server
# then open the displayed URL: http://localhost:30120/orvexorm/?token=...
```

To allow other addresses (not recommended), add before `orvexstudio`:

```cfg
set orvex_studio_allow "127.0.0.1, ::1, 10.0.0.0/24"   # IPs, IPv4 CIDR ranges, or "*"
```

> Stop the Studio (`orvexstudio stop`) as soon as you are done. Never share the URL.
>
> Full documentation: [Studio](https://fxstack-labs.github.io/orvexOrm/docs/guides/studio)

---

## Compatibility

| | Supported |
|---|---|
| FXServer (FiveM and RedM) | 12913 or later (Node 22), Lua 5.4 |
| MySQL | 8.0+ |
| MariaDB | 10.4+ (XAMPP included) |
| PostgreSQL | 14+ |
| oxmysql, mysql-async | No longer used by OrvexORM; other resources may keep them |

Older servers stay on 1.x (tag `v1.3.0`, MySQL 5.7+ and MariaDB 10.2+ through oxmysql
or mysql-async).

---

## What's new in 2.0

2.0 connects to the database by itself. The full list is in the [CHANGELOG](https://github.com/FXStack-Labs/orvexOrm/blob/main/CHANGELOG.md) and
the breaking changes in the [migration guide](https://fxstack-labs.github.io/orvexOrm/docs/migration-2.0).

- **Built-in driver**: no more oxmysql or mysql-async, `ensure orvexorm` and one convar are enough.
- **Three databases**: MySQL, MariaDB and PostgreSQL, with the same Lua code.
- **TLS** required towards a remote database, certificate verified by default.
- **Interactive transactions** (`OrvexORM.interactive`): read, decide then write on the same
  connection, with `lockForUpdate()`.
- **Typed errors** with a stable code, raised instead of returning `nil`.
- **Upsert with a target** (`conflict`), `exact_string` type, `OrvexORM.binary`, slow query
  log (`orvex_slow_query_ms`).
- **Check before upgrading**: `update`/`delete` count matched rows, BLOBs
  come back as strings, `@name` parameters and multiple statements are rejected.

## What's new in v1.3.0

A bug-fix and hardening release. The full list and the behavior changes
are in the [CHANGELOG](https://github.com/FXStack-Labs/orvexOrm/blob/main/CHANGELOG.md). Before upgrading, check these points:

- **Import**: `server_script '@orvexorm/lib/import.lua'` loads the ORM into your resource. Instance
  and builder methods finally work from one resource to another.
- **Return values**: `update`, `delete`, `increment`... return the number of affected rows.
- **Conditions**: operators in a table are written `{ money = OrvexORM.op(">", 100) }`; the old form
  `{ money = { ">", 100 } }` raises an error. Values must be strings, booleans or finite numbers:
  never pass a client event argument without converting it. Class-level writes accept only equalities.
- **Migrations**: `migrate()` / `rollback()` raise an error at the first failing migration. Names
  are unique across the whole database (prefix them with your resource name) and `rollback()` only reverts the migrations
  of the resource that calls it.
- **Studio**: loopback only by default (`orvex_studio_allow`), token in a header for the API,
  `orvex_studio_token` rejected if it is too weak. Studio writes finally work on a real FXServer.
- **Drivers**: a custom driver without `:transaction()` is rejected for transactions, unless you use
  `OrvexAdapter.new(driver, { allowNonAtomicTransactions = true })`.
- **Queries**: a join on a model selects `table.*` by default; an unknown field type raises
  an error.
- **Hooks**: class-level writes trigger the new hooks `before/afterBulkUpdate`,
  `before/afterBulkDelete`, `before/afterUpsert` and `afterBulkCreate`.
- **SQL**: identifiers in backticks (`group`, `key`, `order` usable as column names),
  `orWhere` no longer bypasses soft delete, `limit`/`offset` are validated.

## What's new in v1.2.0

- **Important fix**: reads through the global oxmysql API (`MySQL.prepare`) could
  return a "flattened" row instead of an array of rows. `find()`/`findAll()`
  now go through `MySQL.query`. Under mysql-async, `create()` now retrieves
  the real `insertId`.
- **Batched eager loading**: `findAll(where, { include = {...} })` loads each relation
  in a single `IN (...)` query instead of one query per row.
- **`countByRelation`**: a single `GROUP BY` query instead of N COUNT queries.
- **`instance:toTable()`**: clean copy without internal fields, usable as is with
  `TriggerClientEvent` and `json.encode`.
- **`instance:refresh()`**, **`Model.all()`**, **`Builder:whereRaw()`**,
  **`OrvexORM.cacheStats()`**.
- **Cache**: JSON decoding no longer modifies cached rows (repeated hits could
  corrupt them); added hits/misses counters.
- **`upsert`** with `timestamps = true` no longer overwrites `created_at` on duplicates.
- **Studio**: per-IP anti-bruteforce, mysql-async compatibility, additional safeguards.

### v1.2.1 fix

- Shared execution and SQL error handling in the Studio.
- Centralized key and table conventions for relations.
- Removed duplicate processing when counting relations.

---

## Contributing

Contributions are welcome! Feel free to open an [issue](https://github.com/FXStack-Labs/orvexOrm/issues) or a [pull request](https://github.com/FXStack-Labs/orvexOrm/pulls).

Before proposing a change, read the [contributing guide](https://github.com/FXStack-Labs/orvexOrm/blob/main/CONTRIBUTING.md): prerequisites
(Lua 5.4, luacheck 1.2.0), test and lint commands, code conventions, documentation in FR
then EN, and the release process.

---

## License

[MIT](LICENSE) — open source, free to use.
