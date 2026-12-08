---
sidebar_position: 1
title: "Defining models — FiveM Lua ORM"
sidebar_label: "Models"
description: "Declare an OrvexORM model for a MySQL, MariaDB or PostgreSQL table in Lua on FiveM: column types, json fields, primary key, options, hooks, scopes and relations."
---

# Models

A **model** is the link between your Lua code and a table in your database. It's through the model that you can create, read, update, and delete data without writing SQL.

## Creating a model

```lua
local User = OrvexORM.model("users", {
    identifier = "string",
    money      = "number",
    job        = "string",
}, { primaryKey = "identifier" })
```

### The 3 arguments of `ORM.model()`

| Argument | Description | Example |
|---|---|---|
| `tableName` | The exact name of your MySQL table | `"users"` |
| `fields` | The columns and their types | `{ money = "number" }` |
| `opts` | Options (optional) | `{ primaryKey = "identifier" }` |

## Available types

When defining your schema, you need to specify what **type** of data each column contains:

| Type | Description | Example value |
|---|---|---|
| `"string"` | Text, compared without letter case | `"license:abc"`, `"police"` |
| `"exact_string"` | Text compared with its letter case (tokens, keys) | `"aB3xZ9"` |
| `"number"` | A number | `500`, `-20` |
| `"float"` | A decimal number (`DOUBLE` column with `sync()`) | `19.99` |
| `"boolean"` | True or false | `true`, `false` |
| `"json"` | A Lua table (saved as JSON) | `{ x = 1, y = 2 }` |
| `"auto"` | Any value: a table is saved as JSON, anything else as is (see [JSON columns](/docs/guides/json-columns)) | `{ x = 1 }`, `"text"` |
| `"date"` | A date | `"2024-03-15"` |
| `"datetime"` | Date and time | `"2024-03-15 14:30:00"` |
| `"timestamp"` | Timestamp | `"2024-03-15 14:30:00"` |

### `string` or `exact_string`

A `string` column is compared without letter case, as with the default collations of MySQL and MariaDB: `where({ name = "bob" })` also finds `"Bob"`. On PostgreSQL the ORM writes `LOWER(col) = LOWER(?)` and `ILIKE` for that.

For a session token, an API key, a hash, a license or an identifier whose letter case matters, declare the column as `exact_string`: equality, `IN`, `LIKE` and the target of an `upsert` then keep the case on PostgreSQL. On MySQL and MariaDB the column's collation decides: `Model.sync()` creates an `exact_string` column as `utf8mb4_bin`, but an existing table keeps its collation, which you switch to `utf8mb4_bin` yourself.

:::caution[Tokens and secrets on PostgreSQL]
A `string` column holding a token also accepts the other letter cases of that token: `where({ token = clientToken })` finds `"ABC"` for `"abc"`. Declare these columns as `exact_string`.
:::

### The `json` type in detail

The `json` type is special: it lets you save **Lua tables** directly in the database. OrvexORM automatically converts them to JSON for storage, and converts them back to tables when you read them.

```lua
local Player = OrvexORM.model("players", {
    identifier = "string",
    position   = "json",    -- will be stored as '{"x":100,"y":200,"z":50}'
    inventory  = "json",    -- will be stored as '[{"item":"bread","count":5}]'
})

-- Save a position
Player.create({
    identifier = "license:abc",
    position   = { x = 100.0, y = 200.0, z = 50.0 },   -- Lua table
    inventory  = { { item = "bread", count = 5 } },
})

-- When you read it, it's automatically converted back to a Lua table
local p = Player.find({ identifier = "license:abc" })
print(p.position.x)  -- 100.0 (it's a table, not text)
```

## The primary key

The **primary key** (`primaryKey`) tells OrvexORM which column uniquely identifies each row.

```lua
-- Custom primary key
local User = OrvexORM.model("users", {
    identifier = "string",
    money      = "number",
}, { primaryKey = "identifier" })

-- Default primary key (= "id")
local Vehicle = OrvexORM.model("vehicles", {
    id    = "number",
    plate = "string",
    model = "string",
})
-- No need to specify primaryKey, it defaults to "id"
```

:::info[Why does this matter?]
The primary key is automatically used by `:update()` and `:delete()` to know **which row** to modify or delete. If you set the primary key incorrectly, OrvexORM could modify the wrong row!
:::

## Common model examples

### Players

```lua
local User = OrvexORM.model("users", {
    identifier = "string",
    money      = "number",
    bank       = "number",
    job        = "string",
    group      = "string",
}, { primaryKey = "identifier" })
```

### Vehicles

```lua
local Vehicle = OrvexORM.model("vehicles", {
    id       = "number",
    owner    = "string",
    plate    = "string",
    model    = "string",
    garage   = "string",
    fuel     = "number",
    mods     = "json",
}, { primaryKey = "id" })
```

### Houses

```lua
local House = OrvexORM.model("houses", {
    id       = "number",
    owner    = "string",
    label    = "string",
    price    = "number",
    locked   = "boolean",
    coords   = "json",
}, { primaryKey = "id" })
```

### Inventory

```lua
local Inventory = OrvexORM.model("inventories", {
    id         = "number",
    owner      = "string",
    item_name  = "string",
    quantity   = "number",
    metadata   = "json",
}, { primaryKey = "id" })
```

## Reserved column names

Column and table names are always wrapped in backticks in the generated SQL: a `group`, `key`, `order` or `rank` column (like in the *Players* example above) works without any precaution. Names may only contain letters, digits, `_` and `.`, with no empty segment (`a..b`, `.a` and `a.` are refused).

## What the schema controls

The schema (`fields`) is not just a hint: a write with a key missing from the schema is **rejected** (`Unknown field 'x'`). Declare every column you write. The only exceptions: `created_at` / `updated_at` with `timestamps = true` and `deleted_at` with `softDelete = true`, which the ORM manages. Your data cannot write them: never `deleted_at` (use `delete()` / `restore()`), `created_at` / `updated_at` only with `allowManagedColumns = true`. See [Validation](/docs/guides/validation#unknown-columns).

Every type must be one of `string`, `exact_string`, `number`, `float`, `boolean`, `json`, `auto`, `date`, `datetime`, `timestamp`. An unknown type (a typo such as `"int"` or `"text"`) raises an error from `OrvexORM.model(...)` on, instead of disabling the check for that field.

## All options

| Option | Default | Role |
|---|---|---|
| `primaryKey` | `"id"` | Column that identifies a row |
| `timestamps` | `false` | Fills `created_at` / `updated_at` |
| `softDelete` | `false` | `delete()` fills `deleted_at` instead of deleting |
| `allowManagedColumns` | `false` | Lets your data set `created_at` / `updated_at` (imports) |
| `hooks` | `nil` | One hook per event (see [Hooks](/docs/api/model#hooks-lifecycle)) |
| `scopes` | `nil` | Reusable filters, callable as methods |
| `relations` | `nil` | Callback declaring the relations, run by `applyRelations()` |
| `adapter` | default | Adapter of this model only |
| `cache` | global cache | Cache of this model only (see [Cache](/docs/guides/cache#one-cache-per-model)) |

## Inline hooks and scopes

You can declare hooks and scopes directly in the model definition (one hook per event in `hooks`; use `User.hook(event, fn)` to add more):

```lua
local User = OrvexORM.model("users", {
    identifier = "string",
    money      = "number",
    job        = "string",
}, {
    primaryKey = "identifier",
    hooks = {
        beforeCreate = function(data)
            data.money = data.money or 500  -- default value
        end,
        afterDelete = function(instance)
            print("Player deleted: " .. instance.identifier)
        end,
        -- Class-level write (User.update(data, where)): no instance
        afterBulkUpdate = function(data, where, affected)
            print(affected .. " player(s) updated")
        end,
    },
    scopes = {
        rich = function(b) b:where("money", ">", 10000) end,
        cops = function(b) b:where({ job = "police" }) end,
    },
})

-- Scopes are callable as direct methods!
local riches = User.rich():get()
local richCops = User.rich():where({ job = "police" }):get()
```

## Inline relations

You can also declare relations in the model definition through a callback:

```lua
local User = OrvexORM.model("users", {
    identifier = "string",
    money      = "number",
}, {
    primaryKey = "identifier",
    relations = function(M)
        M.hasMany("vehicles", Vehicle, { foreignKey = "owner_id" })
        M.hasOne("profile", Profile, { foreignKey = "user_id" })
    end,
})

-- Call once every model has been created
User.applyRelations()
```

:::tip[Why `applyRelations()`?]
Relations reference other models. When you declare them inline, those models must already exist. Call `applyRelations()` once all your models are created.
:::
