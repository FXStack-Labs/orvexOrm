---
sidebar_position: 7
title: "Atomic and interactive transactions — FiveM Lua ORM"
sidebar_label: "Transactions"
description: "Group atomic writes with OrvexORM on FiveM (MySQL, MariaDB, PostgreSQL): callback and builder syntaxes, tx:* methods, interactive transactions and a safe money transfer in Lua."
---

# Transactions

A **transaction** runs several queries **atomically**: either they all succeed, or none of them is applied. It is essential when several writes must stay consistent with each other.

## How it works

An OrvexORM transaction is a **list of queries**: you add them with the `tx:*` methods, then they are sent together to the driver on `commit()`, on a single connection, between a `BEGIN` and a `COMMIT`. If one of them **fails** (SQL error), the database rolls back all the others.

Two important consequences:

1. **Nothing runs before the commit.** So you cannot read a value or check the result of a query in the middle of a transaction. To read then write, use an [interactive transaction](#interactive-transactions).
2. **A query that matches no row is not a failure.** An `UPDATE ... WHERE money >= ?` that finds nothing succeeds (0 rows changed): the next queries still run and `commit()` returns `true`. See [Money transfer](#money-transfer) for the right way to do it.

### Callback syntax (recommended)

Pass a function: the commit happens automatically at the end.

```lua
local success = OrvexORM.transaction(function(tx)
    tx:insert("users", { identifier = "license:abc", money = 500 })
    tx:update("users", { money = 1000 }, { identifier = "license:def" })
    tx:delete("logs", { identifier = "license:old" })
end)
-- Auto-commit at the end of the function!

if success then
    print("Transaction succeeded!")
else
    print("Transaction failed, nothing was applied")
end
```

If the function **raises an error**, nothing is sent: the transaction is not committed and the error propagates to the caller.

The function does not need to call `tx:commit()`: the transaction is committed once it returns. If it calls it anyway, the queries are still sent only once: a successful `commit()` empties the list, and the automatic commit then sends only the queries added since.

### Builder syntax (manual)

```lua
local tx = OrvexORM.transaction()

-- Add operations (nothing is executed yet)
tx:insert("users", { identifier = "license:abc", money = 500 })
tx:update("users", { money = 1000 }, { identifier = "license:def" })
tx:delete("logs", { identifier = "license:old" })

-- Everything is executed at once, atomically
local success = tx:commit()
```

:::tip[Which syntax should I choose?]
The **callback syntax** is recommended: you never forget the `commit()`. The builder syntax is useful to build the transaction dynamically (loops, conditions...).
:::

## What is part of the transaction (and what is not)

:::danger[Only `tx:*` methods are transactional]
Inside the callback, a model call (`User.create`, `User.update`, `player:update`, `player:delete`...) is **executed immediately, outside the transaction**. It is not rolled back if the transaction fails.

```lua
OrvexORM.transaction(function(tx)
    tx:delete("vehicles", { owner = id })              -- in the transaction
    User.update({ money = 0 }, { identifier = id })    -- NOT in the transaction: already executed
end)
```
:::

The `tx:insert`, `tx:update`, `tx:upsert` and `tx:delete` methods build the SQL straight from the table name and the data. They **do not go through** the model, so:

| Model feature | With `tx:*` |
|---|---|
| Type validation and unknown-column rejection | No |
| JSON encoding of `json` / `auto` columns | No: encode yourself with `json.encode` |
| `created_at` / `updated_at` (timestamps) | No: set them yourself |
| Soft delete (`tx:delete` is a real `DELETE`) | No |
| Hooks (`beforeCreate`, `afterUpdate`...) | No |
| Cache invalidation | Yes, after a successful commit (global cache) |

The cache shared by models (`OrvexORM.enableCache`) is invalidated for every table written, **once the commit succeeds** (and flushed entirely for an `addRaw` whose table cannot be told). A model created with its own `opts.cache` is not covered: call `Model.flushCache()` after the transaction.

## Available methods

The `data` values given to `tx:insert`, `tx:update` and `tx:upsert` must be strings, booleans or finite numbers. `OrvexORM.NULL` writes a SQL `NULL` (see [`ORM.NULL`](/docs/api/orm#ormnull)). A table, a function, `NaN` or infinity raise `[OrvexORM] <method>('<table>') column '<column>': the value must be ...` right away, before the commit.

### `tx:insert(table, data)`

```lua
tx:insert("users", { identifier = "license:abc", money = 500, job = "police" })
```

### `tx:update(table, data, where)`

```lua
tx:update("users", { money = 0 }, { identifier = "license:abc" })
```

### `tx:delete(table, where)`

```lua
tx:delete("users", { identifier = "license:abc" })
```

### `tx:upsert(table, data)`

```lua
tx:upsert("users", { identifier = "license:abc", money = 2000 })
```

Without a model there is no primary key to target. On PostgreSQL `conflict` is therefore required and names the conflict target; on MySQL and MariaDB any unique key triggers the update, and `conflict` only removes its columns from the update:

```lua
tx:upsert("users", { identifier = "license:abc", money = 2000 }, { conflict = { "identifier" } })
```

`conflict` must be an array of column names: a lone string (`{ conflict = "identifier" }`) is refused on every database. On MySQL and MariaDB the target is not enforced: if `data` carries the primary key or another unique column of another row, that row is updated. Put no key that came from a client in `data`.

### `tx:addRaw(sql, params)`

For custom SQL queries (always with `?`, never string concatenation):

```lua
tx:addRaw("UPDATE users SET money = money + ? WHERE job = ?", { 100, "police" })
```

Params are checked like those of `ORM.raw`: each value must be a string, a boolean or a finite number, otherwise the call raises `[OrvexORM] tx:addRaw() param <n>: the value must be a string, number or boolean, got table`. An array with a hole (`{ 1, nil, 3 }`) is refused too. `OrvexORM.NULL` is refused too (`ORM.NULL is only a write value`): for a `NULL`, write it directly in the SQL.

Transaction control and table locks (`BEGIN`, `COMMIT`, `ROLLBACK`, `SAVEPOINT`, `LOCK TABLES`...) are refused in a batch: with the bundled driver, `commit()` returns `false` with the cause `query N failed: STATEMENT_UNSUPPORTED: ...`, and no query of the batch runs.

### `tx:commit()` → `boolean`

Executes all the queries at once and returns four values:

1. `success` (`boolean`): `true` if the driver applied everything, `false` otherwise;
2. `partiallyCommitted` (`boolean`): `true` when a failed commit still applied some of the queries. This only happens in non-atomic mode (adapter created with `allowNonAtomicTransactions`);
3. `cause` (`string?`): why the commit failed, when the adapter knows it, for example `query 2 failed: UNIQUE_VIOLATION: duplicate value on constraint users_pkey`;
4. `err` (`OrvexDbError?`): with the bundled driver, the typed error of the failing query, to compare `err.code` (and read `err.index`) rather than the text of `cause`.

A successful `commit()` empties the list: a second call sends nothing and returns `true, false`. A failed one keeps its queries, so calling `commit()` again retries them (in non-atomic mode, that also sends again the queries already applied). An empty transaction returns `true, false` without sending anything. A failure whose cause is known is also logged as a warning (`[OrvexORM] transaction commit failed`). The first value is unchanged: code that only reads `success` keeps working. `OrvexORM.transaction(fn)` returns the same four values.

```lua
local success, partial, cause = OrvexORM.transaction(function(tx) ... end)
if not success and partial then
    print("^1Partial commit: " .. tostring(cause) .. "^0")
end
```

:::caution[A failure can also raise an error]
A failing query of the batch gives `false`, with the cause `query N failed: CODE: message`. A timeout or a connection lost during a query of the batch gives `false` too, with `query N failed: QUERY_TIMEOUT: ...` or `query N failed: CONNECTION_LOST: ...`. Only an outage that prevents the transaction itself raises a [typed error](/docs/guides/errors): unreachable database or open breaker (`CONNECT_FAILED`), saturated pool before the batch starts (`POOL_TIMEOUT`, `POOL_BUSY`), no answer to the `COMMIT` (`COMMIT_UNKNOWN`: nobody knows whether the data is written) or a driver that no longer answers (`DRIVER_UNRESPONSIVE`). A query of the batch that commits the transaction by itself (DDL such as `ALTER TABLE` on MySQL and MariaDB) also raises `COMMIT_UNKNOWN`, even when it fails, since MySQL and MariaDB commit before running a DDL statement: the queries before it are written, the next ones did not run. If you always need a boolean, wrap the call in `pcall`:

```lua
local ok, result = pcall(OrvexORM.transaction, function(tx) ... end)
local success = ok and result == true
```
:::

### `tx:getQueries()` → `table`

Returns the list of pending queries (`{ query = "...", values = {...} }`), useful for debugging.

### Custom adapter

`OrvexORM.transaction(fn, adapter)` and `OrvexORM.transaction(adapter)` use the given adapter instead of the default one. If its driver does not implement `transaction`, `commit()` **raises an error**, unless the adapter was created with `OrvexAdapter.new(driver, { allowNonAtomicTransactions = true })`: the queries then run **one by one, without atomicity**; if one fails after others were applied, `commit()` returns `false` but still invalidates the cache of the tables it touched. See [setAdapter](/docs/api/orm#ormsetadapteradapter).

## Interactive transactions

Since 2.0, `OrvexORM.interactive` opens a transaction on **one reserved connection**: you read a value, decide, then write, and everything is committed when the function returns. Rows read with `lockForUpdate()` stay locked until the commit or the rollback: no other purchase can change the balance between your read and your write.

```lua
local ok, result = OrvexORM.interactive(function(tx)
    local Accounts = tx:model(Account)
    local buyer = Accounts.query():where("owner", identifier):lockForUpdate():first()
    if buyer.balance < price then
        error("not enough money", 0)  -- rollback, nothing is written
    end
    Accounts.update({ balance = buyer.balance - price }, { owner = identifier })
    tx:query("INSERT INTO vehicles (owner, model) VALUES (?, ?)", { identifier, model })
    return buyer.balance - price
end)

if ok then
    print("New balance: " .. result)
else
    print("Purchase cancelled: " .. tostring(result))
end
```

Like every query, `OrvexORM.interactive` must run in a thread (`CreateThread`, an event or command handler).

### What `OrvexORM.interactive(fn, opts)` returns

| Situation | Returns |
|---|---|
| `fn` returns and the commit succeeds | `true`, then the value `fn` returned |
| `fn` raises an error | `false`, then the error; the transaction is rolled back |
| A query fails (duplicate, deadlock...) | `false`, then the typed error (`err.code`); the transaction is rolled back |
| No room for a session (quota) | `false`, then the `POOL_TIMEOUT` error |
| The database refuses the `COMMIT` (`SERIALIZATION_FAILURE`...) | `false`, then the error; nothing is written |
| Connection lost during the `COMMIT` | **raised** `COMMIT_UNKNOWN` error: nobody knows whether the data was written |
| A statement commits the transaction by itself (DDL such as `ALTER TABLE` on MySQL and MariaDB, even one that fails) | **raised** `COMMIT_UNKNOWN` error: what ran before is written, even if `fn` caught the error; the rest of the session is refused |

In the `false` cases, nothing was written through `tx`. With [`opts.retries`](#options), a `DEADLOCK` or a `SERIALIZATION_FAILURE` runs `fn` again before anything is returned. `COMMIT_UNKNOWN` is raised on purpose: before retrying, check in the database whether the write happened.

:::caution[Everything goes through `tx`]
Inside `fn`, only the statements of `tx:query` and of the models returned by `tx:model` are part of the transaction. An unbound model (`Account.update(...)`), `OrvexORM.raw` or `OrvexORM.transaction` run on another connection of the pool: they are committed at once and are not rolled back if the transaction fails. Worse, if they touch a row the transaction locked (`lockForUpdate`), they wait for that lock until `orvex_transaction_timeout` (30 s by default); the session is then rolled back and `OrvexORM.interactive` returns `false`, although their write is done.

In debug mode (`OrvexORM.debug(true)`), the ORM reports each of these statements with a warning "statement sent on the pool from inside ORM.interactive".
:::

### The `tx` methods

- `tx:query(sql, params, opts)` runs a query in the transaction and returns the full result (`rows`, `affectedRows`, `insertId`). Values **always** go through `?` params, never into the SQL text.
- `tx:model(Model)` returns the model bound to the transaction: same fields, hooks, scopes and relations (including those added after `ORM.model` with `Model.beforeCreate(...)`, `Model.scope(...)` or `Model.hasMany(...)`), but its queries run on the reserved connection and never read the cache. Its queries accept `lockForUpdate()`. A hook or scope added on the bound model stays on it: the original model does not change.
- `tx:isOpen()` tells whether the transaction is still running.

`tx:model` refuses a model declared on another adapter (`opts.adapter`), or before an `OrvexORM.setAdapter`: its statements would reach the transaction's database instead of its own. A relation to such a model stays declared, but using it inside the transaction (`include`, `whereHas`) raises the same error.

`lockForUpdate()` adds `FOR UPDATE` to the query. It is only accepted on a model obtained with `tx:model`: outside a transaction the lock would be released at the end of the query, so the call raises an error. It is refused with `distinct`, `groupBy` and `having`, and with an outer join (`leftJoin`, `rightJoin`): PostgreSQL does not lock the nullable side of an outer join, MySQL does, and the same call must behave the same on all three databases. `count`, `sum`, `avg`, `min` and `max` of a locked query also raise an error, because an aggregate locks no row: lock the rows with `get` or `first`, then count them.

Relations loaded by `include` also go through the transaction: the related model is bound in turn, and its reads see the transaction's writes.

### Options

```lua
OrvexORM.interactive(fn, {
    isolation = "SERIALIZABLE",  -- READ UNCOMMITTED, READ COMMITTED, REPEATABLE READ or SERIALIZABLE
    readOnly = true,             -- refuse every write
    timeoutMs = 10000,           -- time limit of the transaction
    retries = 3,                 -- run fn again after a deadlock (0 by default)
})
```

Without `isolation`, the transaction uses the level of `orvex_transaction_isolation_level` (`READ COMMITTED` by default).

`retries` (0 to 10, 0 by default) runs the whole of `fn` again when the transaction failed on `DEADLOCK` or `SERIALIZATION_FAILURE`, answered by a statement of `tx` or by the `COMMIT`: on these two errors the database has undone the whole transaction, so nothing the failed attempt wrote through `tx` is kept. Each new attempt opens a new session, with its own time limit, after a short random pause: between half a ceiling and that ceiling, which is 25 ms before the first retry, doubles at each retry and stops at 1 s. When every attempt fails, `OrvexORM.interactive` returns `false` and the last error. Each retry writes a warning to the log, with the code and the attempt number, never the SQL or a param.

There is no retry after any other error: not after `LOCK_TIMEOUT` (MySQL only undoes the statement that waited, not the transaction), nor after a Lua error of `fn`, a rollback the driver did not confirm, or `COMMIT_UNKNOWN`, which is still raised. A deadlock is retried only if it reaches `OrvexORM.interactive`: if `fn` catches it with `pcall` and carries on, the commit fails with `TX_ABORTED`, which is not retried. A `DEADLOCK` raised by a query `fn` runs outside `tx` (an unbound model, `OrvexORM.raw`, `OrvexORM.transaction`) is not retried either: the transaction's session did not fail, it is rolled back and the error comes back.

:::danger[`fn` runs again from the start]
**Everything `fn` does outside `tx` is done again at each attempt**: a `TriggerClientEvent`, a `print`, a variable changed outside `fn`, a call to another resource. That includes the writes `fn` makes outside the transaction (an unbound model, `OrvexORM.raw`, `OrvexORM.transaction`): they are not rolled back, and each attempt writes them again. Keep these effects after `OrvexORM.interactive`, once `ok` is `true`, and write through `tx` or `tx:model(Model)`.
:::

### Limits and safety

- **Time limit**: `orvex_transaction_timeout`, 30 s by default and 300 s at most. Past it, the driver interrupts the running query and rolls the transaction back; the next call gets `SESSION_EXPIRED`. `opts.timeoutMs` can only shorten it. `COMMIT` and `ROLLBACK` get the time left, plus a 5 s grace at most.
- **After an error**, the transaction is aborted on all three databases: every later query fails with `TX_ABORTED`, even if you caught the error with `pcall`. There are no savepoints.
- **One query at a time**: two threads using the same `tx` at once get `SESSION_BUSY`. An `OrvexORM.interactive` nested in another one is refused.
- **Quota**: 2 interactive transactions open at once per resource, and at most `poolSize - 2` in all. A third one waits for a free slot, up to the pool wait (`acquireTimeout`, 10 s by default), then returns `POOL_TIMEOUT` with the sessions your resource has open and the total number of sessions. A resource waiting on its own quota never blocks the others, and it cannot have more than `maxWaiting` transactions waiting: beyond that, `POOL_BUSY` at once.
- **Resource stop**: its open transactions are rolled back at once and their locks released, whether the stop comes from the console or from a script (`StopResource`, `ExecuteCommand("stop ...")`, an admin menu). A stop asked by a script is confirmed on the next tick, a few milliseconds later; a fake `onResourceStop` raised with `TriggerEvent` changes nothing. Another resource cannot use a resource's transaction (`SESSION_FOREIGN`).
- **`COMMIT`, `ROLLBACK`, `SAVEPOINT` and `LOCK TABLES`** are refused in `tx:query`: ending the transaction belongs to `OrvexORM.interactive`.
- **Cache**: the tables written by `tx:query` and by the bound models are invalidated after the commit, and after a `COMMIT_UNKNOWN` too. A rolled back transaction leaves the cache as it was.

Keep the function short: while it runs, it holds a pool connection and its locks block other queries on the same rows. Never wait for a player (`Wait`, a network event) inside a transaction.

## Real-world examples

### Money transfer

The classic trap: a conditional debit (`AND money >= ?`) followed by a credit. If player A does not have enough money, the debit matches 0 rows **without an error**, the credit still runs and money appears out of nowhere. A transaction cannot prevent it, since it does not read the affected row count between two queries.

The safe solution: **one conditional statement** that debits and credits at the same time, then a check of its result. A single statement is atomic by nature (InnoDB): either both rows change, or none does.

```lua
--- Returns true if the transfer happened.
local function transferMoney(fromId, toId, amount)
    if fromId == toId or type(amount) ~= "number" or amount <= 0 then
        return false
    end

    local affected = OrvexORM.rawExec([[
        UPDATE users AS sender
        JOIN users AS receiver ON receiver.identifier = ?
        SET sender.money = sender.money - ?,
            receiver.money = receiver.money + ?
        WHERE sender.identifier = ? AND sender.money >= ?
    ]], { toId, amount, amount, fromId, amount })

    -- 2 rows changed (sender + receiver): transfer done.
    -- 0: insufficient balance or unknown player, nothing changed.
    return affected == 2
end
```

`OrvexORM.rawExec` returns, for an `UPDATE`, the number of rows matched by the condition, on the three databases. It also invalidates the shared cache: here the whole cache, because OrvexORM cannot tell the table of an `UPDATE ... JOIN` (a simple statement only invalidates its table).

`UPDATE ... JOIN` only exists on MySQL and MariaDB. On PostgreSQL, or if you prefer a readable version for the three databases, run the transfer in an [interactive transaction](#interactive-transactions) that locks both rows:

```lua
local function transferMoney(fromId, toId, amount)
    if fromId == toId or type(amount) ~= "number" or amount <= 0 then
        return false
    end
    local ok, done = OrvexORM.interactive(function(tx)
        local Users = tx:model(User)
        local rows = Users.query():whereIn("identifier", { fromId, toId })
            :orderBy("identifier"):lockForUpdate():get()  -- same order everywhere: no deadlock
        local sender, receiver
        for _, row in ipairs(rows) do
            if row.identifier == fromId then sender = row else receiver = row end
        end
        if not sender or not receiver or sender.money < amount then return false end
        Users.update({ money = sender.money - amount }, { identifier = fromId })
        Users.update({ money = receiver.money + amount }, { identifier = toId })
        return true
    end)
    return ok and done
end
```

### Buying a vehicle

Two statements are needed here (an `INSERT` and an `UPDATE`): they cannot be merged. So **each statement is made conditional on the same check**, and the player's row is **locked** with `FOR UPDATE` so that no other purchase changes the balance in between:

```lua
--- Returns true if the vehicle was bought.
local function buyVehicle(playerId, vehicleModel, price)
    local plate = GeneratePlate()  -- your function, unique plates

    local committed = OrvexORM.transaction(function(tx)
        -- 1. Create the vehicle only if the player can pay, and lock their row
        tx:addRaw([[
            INSERT INTO vehicles (owner, model, plate, fuel)
            SELECT identifier, ?, ?, 100 FROM users
            WHERE identifier = ? AND money >= ?
            FOR UPDATE
        ]], { vehicleModel, plate, playerId, price })

        -- 2. Debit with the same condition (the row is locked since step 1)
        tx:addRaw(
            "UPDATE users SET money = money - ? WHERE identifier = ? AND money >= ?",
            { price, playerId, price }
        )
    end)

    -- Insufficient balance: both statements matched 0 rows, nothing changed.
    -- So check that the vehicle really exists.
    return committed and Vehicle.exists({ plate = plate })
end
```

If the balance is too low, neither statement finds a row: nothing is created or debited, and `Vehicle.exists` returns `false`. If two purchases arrive at the same time, the second waits for the first one's lock, then sees the new balance. If MySQL detects a deadlock, the whole transaction fails.

:::tip[Lock-free alternative]
When the order allows it, debit first with a conditional statement **outside a transaction**, check the affected row count, then create the vehicle; if the creation fails, refund. It is easier to read, but not atomic: prefer the version above.
:::

### Deleting a player and their data

Here every statement is unconditional: the transaction is enough.

```lua
local function deletePlayer(identifier)
    local tx = OrvexORM.transaction()

    tx:delete("vehicles", { owner = identifier })
    tx:delete("inventories", { owner = identifier })
    tx:delete("user_roles", { user_id = identifier })
    tx:delete("users", { identifier = identifier })

    return tx:commit()
end
```

:::tip[When should I use a transaction?]
Use a transaction when several writes must succeed or fail **together** and none depends on the result of another. When a write depends on a condition (enough money, stock available...), put the condition **in every statement** and check the result, as in the examples above.
:::

:::info[Async]
`commit()` waits for the database: call it from a thread, an event or a command. See [Async and threads](/docs/getting-started#async-and-threads).
:::
