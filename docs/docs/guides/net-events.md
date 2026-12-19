---
sidebar_position: 13
title: "Net events and the database: safe FiveM handlers"
sidebar_label: "Net events"
description: "Write RegisterNetEvent handlers that query OrvexORM safely: copy source before the first query, identify players by license, check every argument, allowlist client-chosen columns and sorting, choose the written fields yourself."
---

# Net events and the database

A `RegisterNetEvent` handler runs code on the server with arguments sent by a client. A player can trigger it whenever they like, with any values: a cheat menu sends what it wants, not what your UI sends. This page lists the rules to follow when such a handler reaches the database. It links to the existing examples rather than repeating them: [Shape of a server script](/docs/getting-started#shape-of-a-server-script), [Values coming from the client](/docs/guides/query-builder#values-coming-from-the-client) and the [full example](/docs/examples).

The FiveM documentation covers the general side: [listening for events](https://docs.fivem.net/docs/scripting-manual/working-with-events/listening-for-events/), [server security](https://docs.fivem.net/docs/developers/server-security/) and [player IDs](https://docs.fivem.net/docs/scripting-manual/networking/ids/).

## Copy `source` before the first query

Every ORM call **yields**: the handler is suspended until the database answers (see [Async and threads](/docs/getting-started#async-and-threads)). The global `source` is only valid until that first pause. After it, another event may have run in the meantime and `source` no longer names your player.

```lua
RegisterNetEvent("bank:balance", function()
    local src = source            -- first line, before anything that yields
    local license = GetPlayerIdentifierByType(src, "license")
    if not license then return end

    local account = Account.find({ owner = license })
    TriggerClientEvent("bank:balance", src, account and account.balance or 0)
end)
```

Use `src` everywhere afterwards, including in `TriggerClientEvent`.

## Identify the player by license

A server ID (`source`) only lasts for one session: once the player leaves, the same number can be given to someone else. Never store it in a table and never use it as the key of a row. Read the `license` identifier with `GetPlayerIdentifierByType(src, "license")` and use it in your `where`.

Read the license **before** the first query, while you are sure `src` is the right player. If it is `nil`, the player has already left: stop there.

## Check every argument

### Type and bounds

An argument can be of any type: a table where you expect a string, a negative or huge number, a 10 MB string. Check its type and its bounds first, and reject everything else:

```lua
RegisterNetEvent("bank:deposit", function(amount)
    local src = source
    if math.type(amount) ~= "integer" or amount <= 0 or amount > 1000000 then return end
    local license = GetPlayerIdentifierByType(src, "license")
    if not license then return end
    -- ...
end)
```

The ORM already refuses a table, `nil`, `NaN` or infinity as a condition value, and a value that does not match the column's declared type ([Values coming from the client](/docs/guides/query-builder#values-coming-from-the-client)). That check stops an error, not abuse: `amount = -500` is a valid number. The bounds are yours to check.

### Never pass a client table as a whole

`Model.find(payload)` or `query():where(payload)` with a table received from the client lets the client pick the **columns** of the condition, not only the values. The ORM only checks that a column name has the shape of an identifier; it does not check that the column is declared in the model. Build the `where` yourself, key by key:

```lua
-- Never
local vehicle = Vehicle.find(filters)

-- Always
local vehicle = Vehicle.find({ plate = plate, owner = license })
```

A client cannot forge an operator: only a value built by `OrvexORM.op` on the server is read as one.

## Columns, operators and sorting chosen by the client

When the UI lets the player choose a sort column, a filter or a direction, map their choice through a fixed list on the server. The builder **does not refuse** an undeclared column: `orderBy("password_hash")` is accepted as long as the name has a valid shape. Only model validation refuses an unknown field, and only on writes.

```lua
local SORTABLE = { price = true, created_at = true }
local FILTERS  = { min = ">=", max = "<=" }

RegisterNetEvent("shop:list", function(sortColumn, descending, filter, price)
    local src = source
    if not SORTABLE[sortColumn] then sortColumn = "created_at" end
    local direction = descending == true and "DESC" or "ASC"

    local query = Item.query():orderBy(sortColumn, direction):limit(50)
    local operator = FILTERS[filter]
    if operator and math.type(price) == "integer" then
        query = query:where("price", operator, price)
    end
    local items = {}
    for i, item in ipairs(query:get()) do
        items[i] = { name = item.name, price = item.price }  -- only what the UI shows
    end
    TriggerClientEvent("shop:list", src, items)
end)
```

Bound the size of a page too: `limit(50)` above, or `paginate(page, perPage)` with a `perPage` you choose. A `perPage` above `Builder.MAX_PER_PAGE` (1000) raises an error. Send back only the fields the client needs, never whole instances (see [`toTable`](/docs/guides/crud#totable--send-to-the-client)).

For a text search, escape the wildcards with `OrvexORM.escapeLike` ([LIKE](/docs/guides/query-builder#like-text-search)).

## Methods that never take client input

These methods insert their text into the SQL **as it is**. Their values go through `?` placeholders, but the text itself must be written by you, never built from an argument:

| Method | What is inserted as written |
|---|---|
| `whereRaw(clause, params)` | the clause |
| `orderByRaw(sql, params)` | the expression |
| `having(clause, ...)` | the clause |
| `select(columns)` | the column list |
| `groupBy(columns)` | the column list |
| `whereInSub(column, sql, params)` / `whereNotInSub` | the subquery |
| `whereExists(sql, params)` | the subquery |
| `OrvexORM.raw`, `rawExec`, `rawSingle`, `rawScalar` | the whole query |

A client value always goes into `params`, never into the text by concatenation.

## Choose the written fields yourself

Model validation refuses a field the model does not declare. It does not stop a client from writing a field the model **does** declare: `User.update(payload, { identifier = license })` with `payload = { money = 999999999 }` passes validation. Copy the allowed fields one by one:

```lua
RegisterNetEvent("profile:save", function(input)
    local src = source
    if type(input) ~= "table" then return end
    local bio = input.bio
    if type(bio) ~= "string" or #bio > 500 then return end
    local license = GetPlayerIdentifierByType(src, "license")
    if not license then return end

    User.update({ bio = bio }, { identifier = license })
end)
```

The `tx:insert`, `tx:update` and `tx:upsert` methods of [transactions](/docs/guides/transactions) do not go through the model and validate nothing: the same rule applies there, all the more ([When validation triggers](/docs/guides/validation#when-validation-triggers)).

## Errors and repeated calls

### Never send the error to the player

A failing query raises an error. Catch it with `pcall` when the handler must answer the client anyway, and send back a generic answer, or `err.code` at most. Never forward `err.message`, `tostring(err)` or `err.dbMessage`: the database text can copy row values ([Error codes](/docs/guides/errors)).

```lua
local ok, err = pcall(User.update, { bio = bio }, { identifier = license })
if not ok then
    TriggerClientEvent("profile:saved", src, false)
    error(err, 0)  -- still logged on the server
end
TriggerClientEvent("profile:saved", src, true)
```

### Limit how often a player can call

Each trigger of the event sends at least one query. A client that fires it in a loop fills the connection pool and slows down every other resource. Keep a cooldown per player for events that reach the database:

```lua
local lastCall = {}

RegisterNetEvent("shop:list", function()
    local src = source
    local now = GetGameTimer()
    if lastCall[src] and now - lastCall[src] < 1000 then return end
    lastCall[src] = now
    -- ...
end)

AddEventHandler("playerDropped", function()
    lastCall[source] = nil
end)
```

The key is the server ID here on purpose: the table only lives for the session and is cleared when the player leaves.
