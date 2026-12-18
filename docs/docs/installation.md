---
sidebar_position: 2
slug: /installation
title: "Installation on a FiveM or RedM server — Lua ORM"
sidebar_label: "Installation"
description: "Install OrvexORM 2.0 on your FiveM or RedM server: FXServer and Node 22 requirements, MySQL, MariaDB or PostgreSQL connection string, import into your resource and table creation."
---

# Installation

## Prerequisites

- A **FiveM** or **RedM** server running **FXServer 12913 or later** (**Node 22** runtime)
- A **MySQL 8.0+**, **MariaDB 10.4+** (XAMPP included) or **PostgreSQL 14+** database

OrvexORM 2.0 connects to the database by itself, with its own driver: **no other database resource is needed**. The other resources of your server may keep theirs.

:::info[Older server]
On an FXServer older than 12913, the resource does not start. Stay on version 1.x (tag `v1.3.0`) then. Coming from 1.x? Read [Upgrade to 2.0](/docs/migration-2.0).
:::

:::info[RedM]
A [RedM](https://redm.net/) server runs on the same FXServer, with `set gamename rdr3`: install and configure OrvexORM exactly as on FiveM. OrvexORM's manifest declares `game 'common'`, so it loads as is, and needs no `rdr3_warning` line. In your resource, the import is the same `server_script '@orvexorm/lib/import.lua'` line as on FiveM. The first line of `orvexorm status` ends with `game rdr3`, and `info().game` is `"rdr3"`: include it in a bug report.
:::

---

## Method 1: GitHub Release (recommended)

1. Download the `orvexorm-2.x.y.zip` file of a 2.x release from [GitHub Releases](https://github.com/FXStack-Labs/orvexOrm/releases). During the beta, that is the `2.0.0-rc.N` pre-release ("Pre-release" label): GitHub still marks 1.3.0 as "Latest", and 1.3.0 does not read `orvex_connection_string`.
2. Extract the `orvexorm` folder into your `resources/` directory
3. That's it!

```
your-server/
└── resources/
    └── orvexorm/
        ├── dist/orvex-driver.js   ← the driver, already built
        ├── core/*.lua
        ├── database/*.lua
        ├── utils/*.lua
        ├── lib/*.lua
        └── fxmanifest.lua
```

---

## Method 2: txAdmin recipe

A server created by a txAdmin recipe can get OrvexORM at deployment time. Add these tasks to the recipe, replacing `2.x.y` with the version you want:

```yaml title="recipe.yaml"
tasks:
  # ... the tasks of your recipe
  - action: download_file
    url: https://github.com/FXStack-Labs/orvexOrm/releases/download/v2.x.y/orvexorm-2.x.y.zip
    path: ./tmp/orvexorm.zip
  - action: unzip
    src: ./tmp/orvexorm.zip
    dest: ./resources/[db]      # the zip holds the orvexorm folder
```

In the `server.cfg` the recipe writes, give OrvexORM the string txAdmin builds from what you typed in the database step, and start it before the resources that import it:

```cfg title="server.cfg"
set orvex_connection_string "{{dbConnectionString}}"

ensure orvexorm
```

txAdmin only fills `{{svLicense}}` in `server.cfg` by itself. If your recipe does not already have one, end it with a task that fills the other variables:

```yaml title="recipe.yaml"
  - action: replace_string
    mode: all_vars
    file: ./server.cfg
```

txAdmin writes `mysql://user:password@host[:port]/database?charset=utf8mb4`. OrvexORM accepts `charset=utf8mb4` without a warning: the driver always talks utf8mb4. Any other `charset` value is ignored with a warning.

:::caution[The password is copied as typed]
txAdmin does not percent-encode the password. `@`, `#`, `:`, `&` or a `/` alone go through. Three cases fail:

- a `?` cuts the password: startup is refused with `CONFIG_INVALID` and a hint to write it `%3F`;
- a `%` is read as the start of an encoded character: a `%` followed by anything other than two hexadecimal digits is refused, and `%41` would be read as `A`, so the login fails;
- a password holding both `@` and `/` is refused as ambiguous.

With such a password, edit the line in `server.cfg` after deployment and write `?` as `%3F`, `%` as `%25`, `@` as `%40` and `/` as `%2F`. Simpler: choose a password made of letters, digits, `-` and `_`.
:::

---

## Configure the connection

Point at your database in `server.cfg`, **before** `ensure orvexorm`:

```cfg title="server.cfg"
set orvex_connection_string "mysql://user:password@127.0.0.1/your_database_name"
```

The start of the URL picks the database: `mysql://` (MySQL or MariaDB), `mariadb://` or `postgres://`. If you already have a `mysql_connection_string` (the one oxmysql or mysql-async read), OrvexORM reads it when `orvex_connection_string` is missing: there is nothing to change. {/* legacy-driver: compat 1.x */}

```cfg
# XAMPP MariaDB, root user without a password
set orvex_connection_string "mysql://root@localhost/fivem"

# PostgreSQL
set orvex_connection_string "postgres://fivem:password@127.0.0.1:5432/fivem"
```

:::danger[`set`, never `setr` or `sets`]
`setr` sends the value to every player and `sets` publishes it in the server list: your password would be public.
:::

:::caution[Database on another machine]
Towards a host that is not `localhost`, `127.0.0.1`, `::1` or a local socket, TLS is **required** and the certificate is verified. A database in another Docker container or on the local network is concerned. See [Connection and TLS](/docs/guides/connection#tls).
:::

Every option (pool, timeouts, time zone, TLS, socket) is in [Connection and TLS](/docs/guides/connection).

## Start the resource

```cfg title="server.cfg"
set orvex_connection_string "mysql://user:password@127.0.0.1/fivem"

ensure orvexorm
ensure your-resource     # the resources that import the ORM, after orvexorm
```

`orvexorm` must start **before** the resources that import it: otherwise their calls fail with `DRIVER_NOT_LOADED`. The database itself may start later: queries wait for the first connection up to `orvex_boot_wait_ms` (60 s).

At startup, the console prints `[OrvexORM] vX.Y.Z loaded — ready to use`. When the string is missing or malformed, the error message gives the cause (`CONFIG_MISSING`, `CONFIG_INVALID`) without ever copying your password. To check that the database answers, call `OrvexORM.ready()` (see [Verify the installation](#verify-the-installation)).

---

## Use in your resource

Configure your resource to use OrvexORM:

```lua title="your-resource/fxmanifest.lua"
fx_version 'cerulean'
game 'common'

dependency 'orvexorm'
server_script '@orvexorm/lib/import.lua'   -- Loads OrvexORM, before your scripts

server_script 'server.lua'
```

```lua title="your-resource/server.lua"
-- OrvexORM is a global table of your resource
local User = OrvexORM.model("users", {
    identifier = "string",
    money      = "number",
    job        = "string",
}, { primaryKey = "identifier" })
```

### How the import works

Every FiveM resource has its own Lua state. `lib/import.lua` reads the `server_script` list of orvexorm's `fxmanifest.lua` and runs those files **inside your resource**. As a result:

- `OrvexORM` is a real Lua table in your resource: instances (`player:update()`), query builders (`User.query():where()`) and transactions (`tx:insert()`) keep their methods. Every feature (migrations, schema builder, introspection, `OrvexAdapter`, `OrvexCache`) is available.
- **Each resource has its own ORM instance**: its own cache, `OrvexORM.debug()`, `enableCache()` and adapter. Enabling the cache in resource A does not enable it in resource B, and a write made by B does not invalidate A's cache. If several resources write to the same tables, keep the cache off or use a short TTL.
- **The driver, however, is unique**: it runs in the `orvexorm` resource, and every resource shares its connection pool. Your resource calls it through the `orvexorm` exports.
- Importing twice reloads nothing. Included on the client (`shared_script`), the file does nothing: the ORM is server only.
- If the `orvexorm` resource is missing, the import fails with a message asking you to add `dependency 'orvexorm'`.

:::danger[Stop using `exports.orvexorm:lib()`]
The export is kept for backward compatibility, but FiveM exports go through msgpack, which **drops metatables**: rows returned by `find`/`findAll`, `User.query()` builders and the transaction `tx` arrive **without their methods** (`player:update` is `nil`). The first call prints a warning in the console. Replace it with `server_script '@orvexorm/lib/import.lua'`.
:::

---

## Create your tables

You have **4 options**:

### Option A: `sync()` — Automatic creation

The simplest approach. Define your model and call `.sync()`:

```lua
local User = OrvexORM.model("users", {
    identifier = "string",
    money      = "number",
    job        = "string",
}, { primaryKey = "identifier" })

CreateThread(function()
    User.sync() -- Creates the table if it doesn't exist
end)
```

### Option B: Migrations

For a serious project, use **migrations**:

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

CreateThread(function()
    OrvexORM.migrate()
end)
```

See the full guide: [Migrations](/docs/guides/migrations)

### Option C: Introspection — Existing table

If your table already exists, OrvexORM can detect it automatically:

```lua
CreateThread(function()
    -- Generate the model from the existing table (reads information_schema)
    local User = OrvexORM.fromTable("users")

    -- Or just retrieve the fields
    local fields, pk = OrvexORM.introspect("users")
end)
```

### Option D: Manual SQL

```sql
CREATE TABLE IF NOT EXISTS `users` (
    `identifier` VARCHAR(60) NOT NULL,
    `money` INT NOT NULL DEFAULT 0,
    `job` VARCHAR(50) NOT NULL DEFAULT 'unemployed',
    PRIMARY KEY (`identifier`)
);
```

:::tip[Tip]
You can use **HeidiSQL**, **phpMyAdmin**, or **DBeaver** to create your tables visually.
:::

---

## Verify the installation

Add this code to your resource to verify that everything works:

```lua
Citizen.CreateThread(function()
    local ORM = OrvexORM  -- loaded by @orvexorm/lib/import.lua
    local info = ORM.ready()  -- waits for the database, raises a typed error if it is unreachable
    print(("[OrvexORM] %s %s, TLS: %s"):format(info.flavor, info.serverVersion, tostring(info.tls)))
    ORM.debug(true)  -- Enable SQL logs

    local User = ORM.model("users", {
        identifier = "string",
        money      = "number",
    }, { primaryKey = "identifier" })

    User.sync()
    print("^2[OrvexORM] Installation OK !^0")
end)
```

You should see in the console (the first line comes from the `orvexorm` resource itself, at startup, and `vX.Y.Z` there is the installed version):
```
[OrvexORM] vX.Y.Z loaded — ready to use
[OrvexORM] Installation OK !
```

Move on to the [Getting started](/docs/getting-started) page.
