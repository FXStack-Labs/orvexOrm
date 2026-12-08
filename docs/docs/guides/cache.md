---
sidebar_position: 8
title: "Query Cache — FiveM Lua ORM"
sidebar_label: "Cache"
description: "Enable the OrvexORM query cache on FiveM: TTL, LRU eviction, automatic invalidation on writes, hit-rate stats and a dedicated cache per model."
---

# Cache

The **cache** stores query results in memory to avoid unnecessary database calls. If you look up the same player 10 times in 1 second, the database is only queried once.

## Enabling the cache

By default, the cache is **disabled**. To enable it:

```lua
-- Enable with a 60-second TTL (time-to-live for cached data)
OrvexORM.enableCache({ ttl = 60 })
```

The **TTL** (Time To Live) is the duration in seconds that data remains in the cache before being considered stale.

The global cache holds at most **1000 entries**. When it is full, the **least recently read** entry is evicted (LRU). Expired entries are purged as writes happen, at most once per TTL: memory does not grow forever. A result of more than **5000 rows** is not cached (`maxRows` option of a [per-model cache](#one-cache-per-model)): a single large read cannot take over the memory. The cache is bounded in size too: **64 MiB** per cache, estimated from the rows (table headers, fields, string text). Beyond it, the least recently read entries go, and a result larger than that budget is not cached. The estimate tends to overstate the real memory. It costs one pass over the rows each time a result is cached.

:::info[One cache per resource]
The cache lives in the resource's memory. With `@orvexorm/lib/import.lua`, each resource has **its own** cache: `enableCache()` in resource A enables nothing in resource B, and a write made by B does not invalidate A's cache. If several resources (or another script, or a tool such as HeidiSQL) write to the same tables, keep a short TTL or leave the cache off for those models.
:::

## How it works

### Without cache

```lua
-- Each call queries the database
local p1 = User.find({ identifier = "license:abc" })  -- → SQL query
local p2 = User.find({ identifier = "license:abc" })  -- → SQL query (again)
local p3 = User.find({ identifier = "license:abc" })  -- → SQL query (again)
-- = 3 SQL queries
```

### With cache

```lua
OrvexORM.enableCache({ ttl = 30 })

local p1 = User.find({ identifier = "license:abc" })  -- → SQL query (cache miss)
local p2 = User.find({ identifier = "license:abc" })  -- → cache (no SQL!)
local p3 = User.find({ identifier = "license:abc" })  -- → cache (no SQL!)
-- = 1 single SQL query
```

## Automatic invalidation

The cache is **automatically invalidated** when you modify data. You don't have to worry about it.

```lua
local player = User.find({ identifier = "license:abc" })  -- cache miss → SQL
local player = User.find({ identifier = "license:abc" })  -- cache hit

-- Modification → the "users" table cache is cleared
User.update({ money = 1000 }, { identifier = "license:abc" })

local player = User.find({ identifier = "license:abc" })  -- cache miss → SQL (fresh data)
```

Operations that invalidate the cache:

| Operation | Invalidates cache? |
|---|---|
| `create()`, `createMany()`, `createWith()` | Yes |
| `upsert()` | Yes |
| `update()` / `updateWhere()` (class and instance) | Yes |
| `delete()`, `forceDelete()`, `restore()` (class and instance) | Yes |
| `increment()` / `decrement()` | Yes |
| `attach()` / `detach()` | Yes (pivot table) |
| `OrvexORM.transaction` / `tx:commit()` | Yes, for every table written, **after** a successful commit |
| `OrvexORM.raw()` / `rawExec()` that writes | Yes: the written table, or the **whole** cache when it cannot be told |
| `find()` / `findAll()` | No (read-only) |
| `query():get()` | No (read-only) |

Invalidation is **exact**: writing to `users` only drops the entries that read `users` (including through a join or a subquery), not those of `users_logs`. It only costs the number of entries of that table. A qualified or backticked name (`` `users` ``, `db.users`, `` `db`.`users` ``) matches the same `users` table. A read with a comma-separated table list (`FROM users, vehicles`) is invalidated by **any** write, since its tables cannot be listed reliably.

### Tables changed by a foreign key

A foreign key with `ON DELETE CASCADE` (the migrations' default) or `SET NULL`, or a trigger changes other tables than the one written. The ORM invalidates those tables when it knows the link:

- a `belongsTo` relation declared on the child, or `hasOne` / `hasMany` on the parent: writing to the parent also drops the child's cache;
- `belongsToMany`: writing to either model also drops the pivot table;
- `opts.invalidates`: the other tables a write on this model can change.

```lua
local Character = OrvexORM.model("characters", { id = "auto" }, {
    invalidates = { "character_logs" },  -- trigger, or a foreign key with no declared model
})
```

Each adapter has its own cache keys: two models of the same name on two databases (`opts.adapter`) never share their rows.

:::caution[What the cache cannot see]
A write made **outside this resource** (another resource, another SQL script, the Studio, an external tool) invalidates nothing: reads can stay stale until the TTL. Transactions and `raw` only invalidate the **global** cache: a model with its own `opts.cache` must be flushed by hand (`Model.flushCache()`).

A `SELECT` stays a read for the ORM, even when it calls a function that writes: `OrvexORM.raw("SELECT add_money(?, ?)", { id, 100 })` invalidates nothing, and `User.find` can return the old balance until the TTL. After such a call, flush the cache of the tables involved (`User.flushCache()`, or `OrvexORM.flushCache()`).
:::

## Managing the cache manually

### Flush the cache for a model

```lua
User.flushCache()
```

### Flush all caches

```lua
OrvexORM.flushCache()
```

### Disable the cache

```lua
OrvexORM.disableCache()  -- disables and empties the global cache
```

### Checking the statistics

`OrvexORM.cacheStats()` tells you whether your cache is effective:

```lua
local stats = OrvexORM.cacheStats()

print(stats.hits)     -- reads served from the cache
print(stats.misses)   -- reads that queried the database
print(stats.hitRate)  -- ratio hits / (hits + misses)
print(stats.entries)  -- number of entries currently cached
print(stats.maxEntries) -- maximum size (1000 for the global cache)
print(stats.bytes)    -- estimated size of the entries, in bytes
print(stats.maxBytes) -- budget in bytes (64 MiB by default)
```

:::tip[Reading the hitRate]
A `hitRate` close to 1 means most reads come from the cache. If it is very low, your TTL may be too short, or your queries are too varied to benefit from the cache.
:::

## Which TTL to choose?

| Situation | Recommended TTL |
|---|---|
| Data that rarely changes (configs, roles) | `300` (5 minutes) |
| Data that changes often (money, inventory) | `10` - `30` seconds |
| Real-time data (position, health) | Don't use the cache |

:::caution[Beware of caching critical data]
The cache may return slightly stale data (up to the TTL). For critical operations like money transfers, it's safer to **not** cache this data or to use a very short TTL.
:::

## The cache with the Query Builder

The cache also works with the Query Builder:

```lua
-- This query is cached
local cops = User.query()
    :where({ job = "police" })
    :orderBy("money", "DESC")
    :limit(10)
    :get()

-- If the same query is run again within the TTL, the cache is used
local cops2 = User.query()
    :where({ job = "police" })
    :orderBy("money", "DESC")
    :limit(10)
    :get()
-- → no SQL query, identical result from the cache
```

Aggregations (`count`, `sum`, `avg`, `min`, `max`) are also cached. `chunk` / `chunkById` scans are not (they would evict useful entries).

A query with a parameter that is a table, a function or a userdata is **not** cached (its key would not be reliable). Parameters are told apart by type: `1` and `"1"`, or `true` and `"true"`, give different entries. Floating-point numbers are kept without precision loss in the key: two different floats never share an entry.

## One cache per model

A model can have its own cache, with its own settings, through the `cache` option. The global `OrvexCache` class is available in orvexorm and in every resource that uses `lib/import.lua`:

```lua
local Config = OrvexORM.model("server_config", { key = "string", value = "json" }, {
    primaryKey = "key",
    cache = OrvexCache.new({
        ttl = 300,          -- 5 minutes
        maxEntries = 200,   -- default: 1000
        maxRows = 500,      -- default: 5000
    }),
})
```

| `OrvexCache.new` option | Default | Description |
|---|---|---|
| `ttl` | `60` | Time to live in seconds |
| `maxEntries` | `1000` | Maximum number of entries (LRU eviction) |
| `maxRows` | `5000` | Maximum number of rows of a cached result; a larger result is not cached |
| `maxBytes` | `67108864` (64 MiB) | Estimated size of all entries; beyond it, LRU eviction. A result larger than this budget is not cached |
| `sweepInterval` | `ttl` (min. 1 s) | Minimum interval between two purges of expired entries |
| `enabled` | `true` | A cache created this way is **active** right away, even if the global cache is off |

This cache is not affected by `OrvexORM.enableCache`, `disableCache`, `flushCache` or `cacheStats`. Use its methods: `cache:setEnabled(bool)`, `cache:flush()`, `cache:stats()`, `cache:purgeExpired()` (returns the number of entries removed), or `Model.flushCache()`.

:::warning[Joins and separate caches]
A write only invalidates the cache **of the model that writes**. If model A has its own cache and one of its queries joins table B (`A.query():join("b", ...)`, `whereHas`), the result is stored in A's cache: a write made through model B (or its cache) does not purge it, and A can serve stale B rows until the `ttl` expires. Keep related models on the same cache (the global cache by default), or call `A.flushCache()` after writing to B.
:::
