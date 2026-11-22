---
sidebar_position: 3
slug: /getting-started
title: "Getting Started — Lua ORM for FiveM Servers"
sidebar_label: "Getting Started"
description: "Get started with OrvexORM on your FiveM server: define a Lua model, call the database from a thread, then create, read, update and delete players."
---

# Getting Started

This guide will show you how to use OrvexORM from start to finish with a concrete example: **managing the players on your server**.

## The "Model" concept

A **model** is like a blueprint that describes a table in your database.

Imagine your `users` table in your database. It has columns: `identifier`, `money`, `job`. The model is the same thing but in Lua:

```lua
local User = OrvexORM.model("users", {
    identifier = "string",   -- the column type
    money      = "number",
    job        = "string",
}, { primaryKey = "identifier" })
```

Let's break down this code:

| Part | Meaning |
|---|---|
| `"users"` | The name of your table in the database |
| `identifier = "string"` | The `identifier` column contains text |
| `money = "number"` | The `money` column contains a number |
| `primaryKey = "identifier"` | The column that uniquely identifies each player |

:::info[What is a primaryKey?]
The **primaryKey** (primary key) is the column that uniquely identifies each row. For FiveM players, it's often `identifier` (the player's license). For other tables, it can be `id` (an auto-incrementing number).

If you don't set a `primaryKey`, OrvexORM will use `id` by default.
:::

---

## Async and threads

Every call that touches the database (`create`, `find`, `update`, `query():get()`, `sync()`, `migrate()`, `transaction`...) **waits for the database's answer**: it suspends (*yields*) the current FiveM coroutine until the result arrives. So it must run in a context that can be suspended:

| Context | ORM calls? |
|---|---|
| `Citizen.CreateThread(function() ... end)` / `CreateThread` | Yes |
| `AddEventHandler` / `RegisterNetEvent` handler | Yes |
| `RegisterCommand` callback | Yes |
| Top level of a file (`server.lua` loaded by the manifest) | **No** |
| Defining a model, relation, scope or hook (`OrvexORM.model`, `User.hasMany`...) | Yes, anywhere: no query |

Outside a thread, the call fails with an explicit message:

```
[OrvexORM] database calls yield and must run inside Citizen.CreateThread, an event handler or another thread (...)
```

### Shape of a server script

```lua title="server.lua"
-- 1. Top level: definitions only (no query)
local User = OrvexORM.model("users", {
    identifier = "string",
    money      = "number",
}, { primaryKey = "identifier" })

local ready = false

-- 2. A startup thread: migrations / sync once, before the rest
CreateThread(function()
    OrvexORM.ready()     -- waits until the database answers (raises otherwise)
    OrvexORM.migrate()   -- or User.sync()
    ready = true
end)

-- 3. Handlers use the models
RegisterNetEvent("myScript:getMoney", function()
    local src = source
    if not ready then return end
    local player = User.find({ identifier = GetPlayerIdentifierByType(src, "license") })
    TriggerClientEvent("myScript:money", src, player and player.money or 0)
end)
```

:::tip[Migrations before the first queries]
Threads run concurrently: a handler can run before `migrate()` has finished. If your handlers need the tables, wait for the migrations (a flag like `ready` above, or run migrations in a resource started earlier).
:::

:::caution[playerConnecting]
`playerConnecting` lets the player in as soon as the handler yields, unless you use **deferrals**. To read the database while the player connects:

```lua
AddEventHandler("playerConnecting", function(name, setKickReason, deferrals)
    local src = source
    deferrals.defer()
    Wait(0)                       -- required before using deferrals
    deferrals.update("Loading your profile...")

    local license = GetPlayerIdentifierByType(src, "license")
    local player = User.findOrCreate({ identifier = license }, { money = 500 })

    deferrals.done()              -- or deferrals.done("reason") to reject
end)
```
:::

In the rest of the documentation, code snippets assume they run in one of these contexts.

### When a query fails

A failing query (duplicate, unreachable database, timeout...) **raises an error**. That error carries a stable code, the same on MySQL, MariaDB and PostgreSQL: catch it with `pcall` and compare its code, never its text.

```lua
local ok, err = pcall(User.create, { identifier = license, money = 500 })
if not ok and OrvexDriver.errorCode(err) == "UNIQUE_VIOLATION" then
    print("This player already exists")
end
```

The list of codes is in [Error codes](/docs/guides/errors).

---

## Create a player

To add a new player to the database:

```lua
local player = User.create({
    identifier = "license:abc123",
    money      = 500,
    job        = "unemployed",
})

print(player.identifier)  -- "license:abc123"
print(player.money)        -- 500
print(player.job)          -- "unemployed"
```

This code automatically generates this SQL query:

```sql
INSERT INTO users (identifier, job, money) VALUES (?, ?, ?)
```

You don't need to write it yourself!

---

## Find a player

To retrieve a player that already exists:

```lua
local player = User.find({ identifier = "license:abc123" })

if player then
    print("Player found! They have " .. player.money .. "$")
else
    print("Player not found")
end
```

:::tip[Always check if the player exists]
`User.find()` returns `nil` if no player matches. Always check with `if player then` before using the result.
:::

---

## Update a player

Once you've found a player, you can update them:

```lua
local player = User.find({ identifier = "license:abc123" })

if player then
    player:update({ money = 1000, job = "police" })
    print(player.money)  -- 1000 (the value is also updated locally)
end
```

:::caution[Watch the syntax]
Notice the `:` (colon) in `player:update()`. This is because `update` is an **instance** method — it applies to a specific player that has already been found.

- `player:update()` = update THIS player (with `:`)
- `User.update()` = update players by condition (with `.`)

We'll cover the difference in more detail on the [CRUD](/docs/guides/crud) page.
:::

---

## Delete a player

```lua
local player = User.find({ identifier = "license:abc123" })

if player then
    player:delete()
    print("Player deleted!")
end
```

---

## Full example

Here's a realistic example for a FiveM server — a system that saves a player's money when they disconnect:

```lua
-- server.lua

-- Define the model (top level: no query)
local User = OrvexORM.model("users", {
    identifier = "string",
    money      = "number",
    job        = "string",
}, { primaryKey = "identifier" })

-- Create the table at startup, in a thread
CreateThread(function()
    OrvexORM.ready()
    User.sync()
end)

-- When a player connects (deferrals: the connection waits for the database)
AddEventHandler("playerConnecting", function(name, setKickReason, deferrals)
    local src = source
    deferrals.defer()
    Wait(0)

    local identifier = GetPlayerIdentifierByType(src, "license")

    -- Find or create the player
    local player, created = User.findOrCreate(
        { identifier = identifier },
        { money = 500, job = "unemployed" }
    )

    if created then
        print("New player created: " .. identifier)
    else
        print("Existing player: " .. identifier .. " with " .. player.money .. "$")
    end
    deferrals.done()
end)

-- When a player disconnects, save their money
AddEventHandler("playerDropped", function()
    local src = source
    local identifier = GetPlayerIdentifierByType(src, "license")
    local currentMoney = GetPlayerMoney(src) -- your function to get the money

    User.update({ money = currentMoney }, { identifier = identifier })
    print("Money saved for " .. identifier)
end)
```

---

## What's next?

Now that you know the basics, you can explore the guides:

| Guide | Description |
|---|---|
| **[Connection and TLS](/docs/guides/connection)** | Connection string, TLS, pool, timeouts and convars |
| **[Databases](/docs/guides/databases)** | MySQL, MariaDB and PostgreSQL: returned types and differences |
| **[Models](/docs/guides/models)** | Everything about creating and configuring models |
| **[CRUD](/docs/guides/crud)** | Create, read, update, delete in detail |
| **[Query Builder](/docs/guides/query-builder)** | Advanced queries: filters, sorting, pagination, joins |
| **[Relations](/docs/guides/relations)** | Link tables together (a player's vehicles, etc.) |
| **[Migrations](/docs/guides/migrations)** | Create your tables automatically or manage database evolution |
| **[Transactions](/docs/guides/transactions)** | Execute multiple queries atomically, or read then write in an interactive transaction |
| **[Error codes](/docs/guides/errors)** | Catch an error and read its code |
| **[Cache](/docs/guides/cache)** | Reduce SQL queries with a TTL cache |
| **[JSON](/docs/guides/json-columns)** | Store Lua tables as JSON automatically |
| **[Studio](/docs/guides/studio)** | Web interface to browse and edit your database |
| **[API conventions](/docs/api/model#conventions)** | Return values, errors, argument order |
