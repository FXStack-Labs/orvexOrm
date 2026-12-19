---
sidebar_position: 4
title: "Query Builder API: methods and SQL — Lua FiveM ORM"
sidebar_label: "Builder (Query Builder)"
description: "OrvexORM Query Builder reference for FiveM: where conditions, ordering, joins, aggregates, pagination and chunking, with the SQL each Lua call generates."
---

# Builder (Query Builder)

The Query Builder lets you build complex queries by chaining methods. You get one with `Model.query()`.

```lua
local builder = User.query()
```

:::info[Identifiers and values]
- **Values** always go through `?` parameters: never concatenated into the SQL. A condition value (including `IN` / `BETWEEN` elements and `after` / `before` cursors) must be a string, a boolean or a finite number: a table, `NaN` or infinity raise an error. See [Values coming from the client](/docs/guides/query-builder#values-coming-from-the-client).
- Column and table **names** are validated (letters, digits, `_` and `.` only, with no empty segment: `a..b`, `.a` or `a.` are refused; otherwise `Invalid SQL identifier`) then wrapped in backticks: `` `group` ``, `` `users`.`money` ``. MySQL reserved words (`group`, `key`, `order`, `rank`...) can therefore be used as column names.
- Operators are limited to `=`, `!=`, `<>`, `>`, `<`, `>=`, `<=`, `LIKE`, `NOT LIKE`, `IN`, `NOT IN`, `BETWEEN`, `IS`, `IS NOT`.
- `:whereRaw()`, `:having()`, `:orderByRaw()`, `:whereExists()`, `:whereInSub()` and `:whereNotInSub()` are inserted **as is**: never put player data in them, pass it as parameters. Their params are checked: each value must be a string, a boolean or a finite number (a table, a function or `nil` raise `[OrvexORM] <method> param <n>: the value must be a string, number or boolean, got <type>`; `OrvexORM.NULL` raises `... ORM.NULL is only a write value; use whereNull() in a where, or write NULL in raw SQL`), and an array with a hole (`{ 1, nil, 3 }`) is refused. `:groupBy()` and `:select()` also keep as is the entries that are not plain column names (expressions, functions): never pass them a value that comes from the client. `:whereIn()` / `:whereNotIn()` only accept an array, always bound as parameters: a string (for example a malformed client event payload) raises an error instead of being inserted as a subquery.

A model with `softDelete` adds the `<table>.deleted_at IS NULL` filter (qualified by its table, so that a joined table with its own `deleted_at` does not make it ambiguous) as a **constraint**: it is always combined with `AND` in front of your conditions, and an `orWhere` cannot bypass it.
:::

---

## Chainable methods

All these methods return the builder, so they can be chained.

### `:where(conditions)`

Adds a WHERE condition (joined with AND).

**4 ways to use it:**

```lua
-- 1. Simple equality (table)
:where({ job = "police" })

-- 2. Equality shortcut (2 arguments, implicit =)
:where("job", "police")

-- 3. With an operator (3 arguments), including IN / BETWEEN / IS
:where("money", ">", 1000)
:where("id", "IN", { 1, 2, 3 })
:where("money", "BETWEEN", { 500, 5000 })

-- 4. Operator inside the table, with OrvexORM.op(operator, value)
:where({ money = OrvexORM.op(">", 1000) })
:where({ job = OrvexORM.op("LIKE", "%poli%") })
:where({ id = OrvexORM.op("IN", { 1, 2, 3 }) })
:where({ money = OrvexORM.op("BETWEEN", { 500, 5000 }) })
:where({ status = OrvexORM.op("!=", "banned") })
:where({ job = OrvexORM.op("IS", "NULL") })
:where({ job = OrvexORM.op("IS NOT", "NULL") })
```

:::caution[No plain table as a value]
In the table form, only a value created by `OrvexORM.op` (alias `OrvexBuilder.op`) is read as an operator. A plain table, such as the old `{ money = { ">", 1000 } }` syntax, raises an error (`a plain table is not a value; build operator conditions with ORM.op(operator, value)`). A client therefore cannot turn an equality into `LIKE '%'` by sending `{ "LIKE", "%" }` instead of a string.
:::

:::tip[2-argument shortcut]
`:where("job", "police")` is equivalent to `:where({ job = "police" })`. It is shorter when you only have one condition.
:::

:::caution[`nil` value]
`:where("job", nil)` or `:where("job", "=", nil)` raises an error (`value is nil, use whereNull() / whereNotNull()`) instead of generating a silently wrong condition. Use `:whereNull("job")`. In the table form, a key set to `nil` does not exist in Lua and is therefore ignored.
:::

---

### `:orWhere(conditions)`

Adds a condition joined with OR. Same forms as `:where()`. In the table form, **each key** is joined with OR, in key order: `:where("x", 1):orWhere({ a = 1, b = 2 })` gives `x = ? OR a = ? OR b = ?`, not `x = ? OR (a = ? AND b = ?)`.

```lua
:where({ job = "police" })
:orWhere({ job = "medic" })
-- SQL: WHERE `job` = ? OR `job` = ?

-- On a model with softDelete, your conditions are grouped after the filter:
-- WHERE `users`.`deleted_at` IS NULL AND (`job` = ? OR `job` = ?)
```

:::caution[AND / OR precedence]
Your conditions are joined in the order you add them, and MySQL evaluates `AND` before `OR`: `:where(a):where(b):orWhere(c)` gives `a AND b OR c`, that is `(a AND b) OR c`. For another grouping, write it with `:whereRaw("(job = ? OR job = ?)", { "police", "medic" })`.
:::

---

### `:whereColumn(first, operator?, second)`

Compares two columns (no parameter). Only comparison operators are accepted: `=`, `!=`, `<>`, `>`, `<`, `>=`, `<=`. `IN`, `BETWEEN`, `LIKE` or `IS` raise an error.

```lua
:whereColumn("updated_at", ">", "created_at")
:whereColumn("users.identifier", "vehicles.owner")  -- implicit =
```

---

### `:orderBy(column, direction?)`

Sorts the results. One sort at a time: a new call replaces the previous one.

| Parameter | Type | Default | Description |
|---|---|---|---|
| `column` | `string` | — | Sort column |
| `direction` | `"ASC" \| "DESC"` | `"ASC"` | Sort direction (case-insensitive; any other value raises an error) |

```lua
:orderBy("money", "DESC")
:orderBy("name")  -- ASC by default
```

---

### `:orderByDesc(column)`

Shortcut for ORDER BY ... DESC.

```lua
:orderByDesc("money")
```

---

### `:orderByAsc(column)`

Shortcut for ORDER BY ... ASC.

```lua
:orderByAsc("name")
```

---

### `:orderByRaw(sql, params?)`

Sorts by an expression the other sorting methods cannot write: `FIELD()`, `CASE ... END`, several columns in one go. The `?` in `sql` are bound to `params`, after the parameters of the `WHERE` and the `HAVING`.

| Parameter | Type | Default | Description |
|---|---|---|---|
| `sql` | `string` | — | Content of the `ORDER BY`, sent as written |
| `params` | `any[]` | `{}` | Values of the `?`, checked like those of `:whereRaw()` |

```lua
:orderByRaw("FIELD(status, ?, ?, ?)", { "open", "pending", "closed" })
:orderByRaw("money DESC, name ASC")
```

Like the other sorting methods, it replaces the previous order, and a later `:orderBy()` replaces it. `:paginate()` and `:chunk()` keep it and add the primary key after it to break ties, except on a grouped, `DISTINCT` or `HAVING` query, where they keep it alone. `:chunkById()`, `:after()` and `:before()` sort by their own column and replace it. `:count()` and the aggregates drop it, its parameters with it. `:exists()` drops it too, unless the rows are locked with `:lockForUpdate()`: then it keeps the order.

The text is inserted as is, with no translation between MySQL and PostgreSQL (`FIELD()` only exists on MySQL and MariaDB): never build it from player input. To let a player choose the sort, keep a fixed list of columns on the server and call `:orderBy()`.

---

### `:latest(column?)`

Sorts by the given column, DESC. Default: `"created_at"`.

```lua
:latest()              -- ORDER BY created_at DESC
:latest("updated_at")  -- ORDER BY updated_at DESC
```

---

### `:oldest(column?)`

Sorts by the given column, ASC. Default: `"created_at"`.

```lua
:oldest()  -- ORDER BY created_at ASC
```

---

### `:limit(n)`

Limits the number of results. `n` must be an integer >= 0 (an integral number or a numeric string such as `"10"`); any other value raises an error, so player input can never reach the SQL.

```lua
:limit(10)
```

---

### `:offset(n)`

Skips the first N results (for pagination). Same rules as `:limit()`. Also works without `:limit()`.

```lua
:offset(20)
```

---

### `:select(columns)`

Sets the columns to select (default: `"*"`), as a comma-separated **string** (whereas `find`'s `opts.select` takes an array). Plain names (`money`, `users.money`, `users.*`) are quoted; expressions (`COUNT(*) AS nb`, `SUM(money) AS total`) are kept as is: never build this string from player input.

```lua
:select("identifier, money")
:select("users.*, profiles.bio")
:select("job, COUNT(*) AS nb")
```

---

### `:leftJoin(table, col1, col2)`

Adds a LEFT JOIN.

```lua
:select("users.*, profiles.bio")
:leftJoin("profiles", "profiles.user_id", "users.identifier")
```

---

### `:innerJoin(table, col1, col2)`

Adds an INNER JOIN.

```lua
:select("users.*, vehicles.plate")
:innerJoin("vehicles", "vehicles.owner_id", "users.identifier")
```

---

### `:rightJoin(table, col1, col2)`

Adds a RIGHT JOIN.

```lua
:select("vehicles.*, users.identifier AS owner_name")
:rightJoin("users", "users.identifier", "vehicles.owner_id")
```

:::caution[Default select with a join]
On a model query (`Model.query()`) with a join, the default select is `table.*` of the model's table, not `*`: otherwise a same-named column of the joined table (`id`...) would overwrite the instance's primary key, and its writes would hit another row. Columns of the joined table are read only when you list them with `:select()`.
:::

---

### `:groupBy(columns)`

Groups the results. Plain column names are wrapped in backticks; any other entry (an expression, a function such as `DATE(created_at)`) is inserted **as is**, without validation.

```lua
:groupBy("job")
:groupBy("job, department")
:groupBy("DATE(created_at)")
```

:::danger[Never client data]
Like `:select()`, `:groupBy()` accepts SQL expressions. A string from a client event (`:groupBy(data.group)`) lets a player inject a subquery. If the grouping depends on the player, pick the column from a fixed list on the server.
:::

---

### `:having(clause, ...params)`

Filters the groups (used with `groupBy`). `clause` is inserted as is and must be a string (otherwise `[OrvexORM] having() requires a SQL string, got <type>`); values go in as parameters. Each parameter must be a string, a boolean or a finite number: a `nil`, even in last position, raises `[OrvexORM] having() param <n>: the value must be a string, number or boolean, got nil`.

```lua
:having("COUNT(*) > ?", 5)
:having("SUM(money) > ?", 10000)
```

Several calls are combined with `AND`, each clause in parentheses, with their params in call order. A single `having` stays without parentheses.

```lua
:having("COUNT(*) > ?", 5):having("SUM(money) > ?", 10000)
-- SQL: HAVING (COUNT(*) > ?) AND (SUM(money) > ?)
```

---

### `:distinct()`

Turns the query into `SELECT DISTINCT`.

```lua
:distinct()
-- SQL: SELECT DISTINCT * FROM users ...
```

---

### `:whereNull(column)`

Keeps the rows where the column is NULL.

```lua
:whereNull("deleted_at")
-- SQL: WHERE deleted_at IS NULL
```

---

### `:whereNotNull(column)`

Keeps the rows where the column is not NULL.

```lua
:whereNotNull("email")
-- SQL: WHERE email IS NOT NULL
```

---

### `:whereIn(column, values)`

Filters with a list of values, bound as parameters. An empty list raises an error (`whereIn requires a non-empty array`): check `#values > 0` before calling. A list with a hole (`{ "police", nil, "medic" }`) raises `[OrvexORM] IN('job'): the array has a nil hole`. Any type other than an array raises an error: for a subquery, use `:whereInSub()`. The list is capped at `OrvexBuilder.MAX_IN_VALUES` values (10,000 by default): above that an error is raised before anything is sent.

```lua
:whereIn("job", { "police", "medic", "fire" })
-- SQL: WHERE job IN (?, ?, ?)
```

---

### `:whereNotIn(column, values)`

Filters with NOT IN (array only, like `:whereIn()`).

```lua
:whereNotIn("id", { 1, 2, 3 })
-- SQL: WHERE id NOT IN (?, ?, ?)
```

---

### `:whereInSub(column, subSQL, params?)`

Filters with an IN subquery. `subSQL` is inserted as is: pass the values in `params`.

```lua
:whereInSub("id", "SELECT user_id FROM active_users WHERE last_login > ?", { "2024-01-01" })
-- SQL: WHERE id IN (SELECT user_id FROM active_users WHERE last_login > ?)
```

---

### `:whereNotInSub(column, subSQL, params?)`

Filters with a NOT IN subquery.

```lua
:whereNotInSub("id", "SELECT user_id FROM banned_users")
-- SQL: WHERE id NOT IN (SELECT user_id FROM banned_users)
```

---

### `:whereBetween(column, min, max)`

Shortcut for BETWEEN.

```lua
:whereBetween("money", 500, 5000)
-- SQL: WHERE money BETWEEN ? AND ?
```

---

### `:whereNotBetween(column, min, max)`

Shortcut for NOT BETWEEN.

```lua
:whereNotBetween("money", 0, 100)
-- SQL: WHERE money NOT BETWEEN ? AND ?
```

---

### `:whereLike(column, pattern)`

Shortcut for LIKE.

```lua
:whereLike("name", "%john%")
-- SQL: WHERE name LIKE ?
```

`%` and `_` keep their wildcard meaning. To search for text typed by a player literally, escape it with [`OrvexORM.escapeLike`](/docs/api/orm#ormescapeliketext):

```lua
:whereLike("name", "%" .. OrvexORM.escapeLike(search) .. "%")
```

---

### `:whereExists(subSQL, params?)`

Filters with `WHERE EXISTS` (subquery).

```lua
:whereExists("SELECT 1 FROM vehicles WHERE vehicles.owner_id = users.id")
-- SQL: WHERE EXISTS (SELECT 1 FROM vehicles WHERE vehicles.owner_id = users.id)
```

---

### `:whereRaw(clause, params?)`

Adds a free SQL clause, wrapped in parentheses and combined with AND with the other conditions.

```lua
:whereRaw("money > ? OR job = ?", { 1000, "police" })
-- SQL: WHERE (money > ? OR job = ?)

:whereRaw("LOWER(name) = ?", { "john" })
-- SQL: WHERE (LOWER(name) = ?)
```

:::caution[SQL injection]
**Always** pass values through `params`, never by string concatenation. `:whereRaw("name = '" .. input .. "'")` is an open door to SQL injection.
:::

The clause is sent as written: write it for your database (see [Databases](/docs/guides/databases#raw-sql)). On PostgreSQL, `??` gives a literal `?`, for the `jsonb` operators: `:whereRaw("data ?? ?", { "vip" })` produces `data ? $1`.

---

### `:after(column, value, direction?)`

Cursor pagination: fetches the rows after a given value, and sorts on that column. `direction` is `"ASC"` (default) or `"DESC"`; with `DESC`, "after" means "smaller".

```lua
-- Fetch the 10 players after ID 50
User.query():after("id", 50):limit(10):get()
-- SQL: WHERE `id` > ? ORDER BY `id` ASC LIMIT 10

User.query():after("id", 50, "DESC"):limit(10):get()
-- SQL: WHERE `id` < ? ORDER BY `id` DESC LIMIT 10
```

The cursor is a **constraint**, like the `softDelete` filter: it is placed with `AND` in front of your conditions, which are wrapped in parentheses. An `orWhere` therefore cannot bypass it, whatever the call order. Its parameter comes first.

```lua
User.query():where({ job = "police" }):orWhere({ job = "medic" }):after("id", 100):get()
-- SQL: WHERE `id` > ? AND (`job` = ? OR `job` = ?) ORDER BY `id` ASC
```

---

### `:before(column, value, direction?)`

Cursor pagination: fetches the rows before a given value.

```lua
User.query():before("id", 50):limit(10):get()
-- SQL: WHERE `id` < ? ORDER BY `id` ASC LIMIT 10
```

---

### `:lockForUpdate()`

Adds `FOR UPDATE`: the rows read stay locked until the transaction ends. Accepted only on a model bound to an [interactive transaction](/docs/guides/transactions#interactive-transactions) (`tx:model(Model)`); anywhere else the call raises an error. Refused with `distinct`, `groupBy`, `having`, an outer join and the aggregates (`count`, `sum`, `avg`, `min`, `max`).

```lua
OrvexORM.interactive(function(tx)
    local acc = tx:model(Account).query():where("owner", id):lockForUpdate():first()
end)
```

---

## Terminal methods

These methods **run** the query and return a result. They wait for the database: call them from a thread, an event or a command ([Async and threads](/docs/getting-started#async-and-threads)).

### `:get()` → `OrvexInstance[]`

Runs the query and returns every row.

```lua
local results = User.query()
    :where({ job = "police" })
    :orderBy("money", "DESC")
    :get()
```

---

### `:first()` → `OrvexInstance | nil`

Runs the query and returns the first row (adds `LIMIT 1` automatically).

```lua
local richest = User.query()
    :orderBy("money", "DESC")
    :first()
```

---

### `:count()` → `integer`

Counts the rows the query would return, ignoring `orderBy`, `limit` and `offset`. With `:distinct()`, `:groupBy()` or `:having()`, the query is counted as a derived table: `count()` returns the number of distinct rows or groups, not the number of raw rows. With the default select, the derived table selects the `groupBy` columns, or else `table.*` of the main table, to avoid the duplicate column names of a join.

```lua
local nb = User.query()
    :where({ job = "police" })
    :count()
```

---

### `:sum(column)` → `number`

Sums the values of a column.

```lua
local total = User.query()
    :where({ job = "police" })
    :sum("money")
```

With `:groupBy()`, `:having()` or `:distinct()`, `sum`, `avg`, `min` and `max` work, like `count()`, on the rows the query returns, through a derived table: `` SELECT SUM(`t`.`money`) AS val FROM (SELECT ...) AS t ``. The aggregated column must therefore be part of the query's selection. With the default selection and a `groupBy`, only the `groupBy` columns are exposed: aggregating another column makes MySQL raise `Unknown column 't.x'`. Add it to `:select()` (for example `:select("job, SUM(money) AS money")`). Without grouping, the SQL is direct, as before.

---

### `:avg(column)` → `number`

Computes the average.

```lua
local avg = User.query():avg("money")
```

---

### `:min(column)` → `any`

Returns the minimum value.

```lua
local min = User.query():min("money")
```

`min` and `max` only turn a canonical decimal string into a number (`"42"`, `"-3.25"`, `"0.5"`, `"0"`). Any other value is returned as is: `"0612345678"`, `"0x1F"`, `" 12 "` or `"1e5"` stay strings, which keeps phone numbers, plates and codes intact. A number of more than 19 digits is converted to a float. `sum` and `avg` always return a number (`0` when there is no row).

`min`, `max` and `pluck` return the driver's value, without the decoding an instance gets: with the bundled driver, a `date`, `datetime` or `timestamp` column gives a number of milliseconds (`1700000000000`), where an instance reads a `"YYYY-MM-DD HH:MM:SS"` string, and a `json` column gives its text.

---

### `:max(column)` → `any`

Returns the maximum value.

```lua
local max = User.query():max("money")
```

---

### `:pluck(column)` → `any[]`

Returns an array with the values of a single column. A qualified column (`"users.job"`) works too. The name is always wrapped in backticks: `pluck("CURRENT_USER")` reads a column named `CURRENT_USER`, never the SQL function. The values are those of the driver, as for `min` and `max` (a date in milliseconds).

```lua
local jobs = User.query():pluck("job")
-- { "police", "medic", "firefighter" }
```

---

### `:keyBy(column)` → `table<any, OrvexInstance>`

Returns the rows in a table keyed by the value of `column`, instead of a list: `byId[row.identifier] = row` without the loop. On a model query the rows are instances, as with `get()`. A qualified column (`"users.identifier"`) is read under its bare name.

```lua
local players = User.query():where("job", "police"):keyBy("identifier")
local cop = players["license:abc"] -- the instance, or nil
```

On a duplicate key, the last row wins: add an `orderBy` if the choice matters. A row whose key is `NULL`, or a key column the query does not select, raises an error instead of losing the row. Keys are read on the instance, so they get the same decoding (a `datetime` column gives its `"YYYY-MM-DD HH:MM:SS"` string).

---

### `:pluckKeyed(valueColumn, keyColumn)` → `table<any, any>`

Returns `valueColumn` keyed by `keyColumn`. The query selects these two columns only and builds no instance.

```lua
local moneyById = User.query():where("job", "police"):pluckKeyed("money", "identifier")
-- { ["license:abc"] = 1500, ["license:def"] = 3000 }
```

Same rules as `keyBy`: the last row wins on a duplicate key, and a `NULL` key raises an error. A `NULL` value leaves its key absent from the table. Both columns are read back under their bare name, so two columns that share it (`pluckKeyed("jobs.id", "users.id")`) are refused: select them under aliases and use `keyBy`. Keys and values are those of the driver, as for `pluck`: a date becomes a number of milliseconds, a `BIGINT` beyond 2^53 a string.

---

### `:exists()` → `boolean`

Checks whether at least one row matches. Does not load the data.

```lua
local hasCops = User.query():where("job", "police"):exists()
```

---

### `:chunk(size, callback)`

Processes the results in batches with `LIMIT` / `OFFSET`, to avoid loading everything into memory. The callback receives `(rows, chunkIndex)`; returning `false` stops the scan. Batches are not cached. A `:limit(n)` set on the builder caps the total number of rows scanned, and the scan starts at its `:offset()`.

```lua
User.query():chunk(100, function(rows, chunkIndex)
    -- process the batch...
    return false -- return false to stop
end)
```

:::caution[Prefer `chunkById` on large tables]
With `OFFSET`, MySQL rereads every previous row for each batch: the cost grows with the table. And if the callback changes rows so that they no longer match the filter (or deletes them), the following batches **skip rows**.
:::

---

### `:chunkById(size, callback, column?)`

Processes in batches with **keyset** pagination: `WHERE column > lastKey ORDER BY column LIMIT size`. Constant cost per batch whatever the table size, and no row is skipped if the callback changes or deletes the batch's rows.

| Parameter | Type | Default | Description |
|---|---|---|---|
| `size` | `integer` | — | Batch size (>= 1) |
| `callback` | `function(rows, chunkIndex)` | — | Returning `false` stops the scan |
| `column` | `string` | `"id"` | A **unique** column present in the selected columns (often the primary key) |

```lua
User.query():where("job", "police"):chunkById(200, function(cops)
    for _, cop in ipairs(cops) do cop:update({ money = 0 }) end
end, "identifier")
```

The builder's sort is replaced by the sort on `column`. A `:limit(n)` set on the builder caps the total number of rows scanned; `:offset()` is refused (a keyset page skips no rows: filter with `:where(column, ">", key)`).

---

### `:paginate(page, perPage?)` → `table`

Paginates the results automatically (2 queries: a `count()` and the page). Returns an object with the data and the pagination metadata. The total is correct with `distinct`, `groupBy` and `having` too. `page` and `perPage` must be integers >= 1; a page so large that the `OFFSET` would overflow raises an error. `perPage` is capped at `OrvexBuilder.MAX_PER_PAGE` (1000 by default), so a value coming from a player cannot load a whole table.

| Parameter | Type | Default | Description |
|---|---|---|---|
| `page` | `integer` | — | Page number (starts at 1) |
| `perPage` | `integer` | `15` | Number of items per page |

```lua
local page = User.query()
    :where({ job = "police" })
    :orderBy("money", "DESC")
    :paginate(2, 10)

-- page.data     → OrvexInstance[] (the results)
-- page.total    → total number of records
-- page.page     → 2
-- page.perPage  → 10
-- page.lastPage → ceil(total / perPage)
```

---

### `:toSQL()` → `string, table`

Returns the generated SQL and the parameters **without running** the query.

```lua
local sql, params = User.query()
    :where({ job = "police" })
    :where("money", ">", 500)
    :toSQL()

print(sql)     -- SELECT * FROM `users` WHERE `job` = ? AND `money` > ?
print(params)  -- { "police", 500 }
```

---

### `:clone()` → `OrvexBuilder`

Returns an independent copy of the builder: conditions added to the copy do not affect the original.

```lua
local cops = User.query():where("job", "police")
local richCops = cops:clone():where("money", ">", 10000)
print(cops:count(), richCops:count())
```

---

## Full examples

### Leaderboard with pagination

```lua
-- Page 2 of the top players (10 per page)
local page2 = User.query()
    :where("money", ">", 0)
    :orderBy("money", "DESC")
    :limit(10)
    :offset(10)
    :get()
```

### Statistics per job

```lua
local stats = User.query()
    :select("job, COUNT(*) as nb, AVG(money) as avg_money")
    :groupBy("job")
    :having("COUNT(*) >= ?", 2)
    :orderBy("avg_money", "DESC")
    :get()
```

### Players with a profile (join)

```lua
local players = User.query()
    :select("users.*, profiles.bio, profiles.avatar")
    :leftJoin("profiles", "profiles.user_id", "users.identifier")
    :where({ job = OrvexORM.op("IN", { "police", "medic" }) })
    :where({ money = OrvexORM.op("BETWEEN", { 1000, 50000 }) })
    :orderBy("money", "DESC")
    :limit(20)
    :get()
```
