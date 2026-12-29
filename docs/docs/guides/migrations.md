---
sidebar_position: 10
title: "Migrations and Table Creation — FiveM Lua ORM"
sidebar_label: "Migrations & Table Creation"
description: "Create MySQL, MariaDB or PostgreSQL tables with sync() or versioned OrvexORM migrations: Schema Builder columns, indexes, foreign keys and per-resource rollback on FiveM."
---

# Migrations & Table Creation

OrvexORM can **create your tables automatically** from your models, or let you write **migrations** to manage the evolution of your database over time.

## Quick creation with `sync()`

The simplest method: you define your model and call `.sync()`. The table is automatically created if it doesn't exist.

```lua
local User = OrvexORM.model("users", {
    identifier = "string",
    money      = "number",
    job        = "string",
}, { primaryKey = "identifier" })

-- Creates the "users" table if it doesn't exist (in a thread: sync() waits for the database)
CreateThread(function()
    User.sync()
end)
```

:::tip[When to use sync()?]
`sync()` is perfect for **development** and **initial testing**. It creates the table if it doesn't exist, but doesn't modify it if it already exists. For structural changes, use **migrations**.
:::

### Type mapping

When you use `sync()`, OrvexORM converts your schema types to the database's types:

| OrvexORM type | MySQL / MariaDB | PostgreSQL |
|---|---|---|
| `"string"` | `VARCHAR(255)` | `VARCHAR(255)` |
| `"exact_string"` | `VARCHAR(255)` in `utf8mb4_bin` | `VARCHAR(255)` |
| `"number"` | `INT` | `INTEGER` |
| `"float"` | `DOUBLE` | `DOUBLE PRECISION` |
| `"boolean"` | `TINYINT(1)` | `BOOLEAN` |
| `"json"` | `JSON` | `JSONB` |
| `"date"` | `DATE` | `DATE` |
| `"datetime"` | `DATETIME` | `TIMESTAMP` |
| `"timestamp"` | `TIMESTAMP` | `TIMESTAMPTZ` |
| `"auto"` | `TEXT` | `TEXT` |

The **primary key** is automatically configured as `NOT NULL`. If it's a `"number"` field, it's also `AUTO_INCREMENT`.

A `"number"` field creates an integer column: MySQL rounds a value such as `19.99`. To store decimals, declare the field as `"float"`.

If the primary key is **not declared** in `fields` (for example the default `id`, which you did not list), `sync()` adds it as the first column: `` `id` INT UNSIGNED NOT NULL AUTO_INCREMENT ``, the same column as `t:id()`. A declared primary key is kept as is.

```lua
local Log = OrvexORM.model("logs", { message = "string" })  -- primaryKey = "id", not declared
-- sync() creates: `id` INT UNSIGNED NOT NULL AUTO_INCREMENT, `message` VARCHAR(255), PRIMARY KEY (`id`)
```

With `timestamps = true`, `sync()` also adds `created_at` and `updated_at`; with `softDelete = true`, `deleted_at`.

## Migrations

Migrations let you version your database changes. Each migration has a unique name, an `up` function (apply) and a `down` function (revert).

### Defining migrations

```lua
OrvexORM.migrations({
    {
        name = "myresource_001_create_users",
        up = function(schema)
            schema:create("users", function(t)
                t:primaryString("identifier", 60)
                t:integer("money")
                t:string("job")
                t:json("position")
                t:timestamp("created_at")
            end)
        end,
        down = function(schema)
            schema:drop("users")
        end,
    },
    {
        name = "myresource_002_create_vehicles",
        up = function(schema)
            schema:create("vehicles", function(t)
                t:id()
                t:string("owner", 60)
                t:string("plate", 10)
                t:string("model")
                t:integer("fuel")
                t:json("mods")
            end)
        end,
        down = function(schema)
            schema:drop("vehicles")
        end,
    },
})
```

### Applying migrations

```lua
CreateThread(function()
    local count = OrvexORM.migrate()
    print(count .. " migration(s) applied")
end)
```

OrvexORM keeps track of already applied migrations in an `orvex_migrations` table. Previously executed migrations are never replayed.

### Several resources on the same database

`orvex_migrations` is shared by every resource using the database. Each row records the **resource** that applied it (`resource` column, added automatically to a table created by an earlier version; older rows have no resource and belong to the resource that lists them). The `finished` column, added the same way, tells whether the `up` reached its end; older rows count as finished.

:::caution[Prefix your migration names]
A migration name is **unique across the whole database**. If two resources each have a `001_create_users` migration, the second one to call `migrate()` gets an error before anything runs:

```
[OrvexORM] Migration '001_create_users' is already recorded by resource 'garage': migration names are shared by every resource on the database, prefix them with your resource name
```

So prefix every name with your resource's: `"garage_001_create_vehicles"`, `"bank_001_create_accounts"`.
:::

Two resources calling `migrate()` at the same instant may get the same batch number. This is harmless: `rollback()` only touches the rows of the resource that calls it.

### Migrations run at the same time

Two concurrent `migrate()` calls (two servers on the same database, or two threads) never run the same `up` twice. Before running `up`, OrvexORM writes the migration's tracking row to `orvex_migrations`, and the unique constraint on the name acts as a reservation: only one call's `INSERT` succeeds. The one that loses stops there and raises an error, since it cannot tell whether the winner's `up` succeeded; the winner applies the rest:

```
[OrvexORM] migration '<name>' is recorded but its run could not be confirmed (another migrate() may be running it, or the reservation timed out): check it and delete its tracking row to retry
```

A `migrate()` that starts **while** another one is still running an `up` stops too, before it runs anything: the row's `finished` column stays false until the `up` has ended.

```
[OrvexORM] migration '<name>' was started but never finished (another migrate() may be running it, or the server stopped during its up): check the schema, then delete its row from orvex_migrations to run it again, or, if it is complete, UPDATE orvex_migrations SET finished = 1 for it
```

If another `migrate()` was indeed running, there is nothing to do: it applies the migrations, and the next start goes through. Otherwise (server stopped, reservation timed out, see below), check the database before touching the row. In the same way, `rollback()` claims each row before its `down` by making its batch number negative: two concurrent `rollback()` calls never run the same `down` twice.

Limits to know about:

- if the server stops during an `up`, the row stays there, not finished: every later `migrate()` and `rollback()` that needs this migration raises the error above. Look at what the `up` had time to do (on MySQL and MariaDB, each DDL statement is applied on its own; on PostgreSQL, it is usually all or nothing), then delete the row to run it again, or set `finished` to `1` (`TRUE` on PostgreSQL);
- if it stops during a `down`, the row keeps a negative batch number: the migration still counts as applied, but `rollback()` no longer targets it until you give its number back by hand;
- a query that exceeds `orvex_query_timeout` (see [Connection and TLS](/docs/guides/connection#timeouts-and-cancellation)) fails the migration, while the database may still run it. The same goes for a `COMMIT_UNKNOWN` or a `DRIVER_UNRESPONSIVE`. The tracking row is then **kept** and `migrate()` raises `[OrvexORM] migration '<name>' timed out and may still be running on the database server (N migration(s) applied before it): its tracking row is kept, check the schema, then delete its row from orvex_migrations to run it again, or, if it is complete, UPDATE orvex_migrations SET finished = 1 for it: <cause>`. If the reservation `INSERT` itself times out, the migration is not run and the error starts with `[OrvexORM] the reservation of migration '<name>' timed out and may still be written`: if the row shows up later, delete it before retrying. Raise this convar before a long migration.

### When a migration fails

`migrate()` stops at the **first** failing migration and **raises an error**:

```
[OrvexORM] Migration of migration 'myresource_003_create_roles' failed (2 migration(s) applied before it): <database error>
```

- the failing migration is **not** recorded in `orvex_migrations` (its reservation is deleted): it will be retried on the next `migrate()`. If that deletion fails too, the error ends with `the tracking row of migration '<name>' could not be removed, delete it before retrying`: delete the row by hand before retrying;
- the following migrations are **not** run;
- the earlier migrations of the same call stay applied and recorded.

A failing statement (the driver raises a [typed error](/docs/guides/errors)) counts as a failure, and so does a statement for which a custom driver returns `nil`. So does an error raised in your `up` function.

If the tracking row cannot be written, the migration is not run at all and `migrate()` raises `[OrvexORM] migration '<name>' could not be recorded, so it was not run (N migration(s) applied before it): <cause>`.

To decide what to do at startup, catch the error:

```lua
CreateThread(function()
    local ok, result = pcall(OrvexORM.migrate)
    if not ok then
        print("^1[Migrations] " .. tostring(result) .. "^0")
        return  -- do not start the rest of the script
    end
    print(result .. " migration(s) applied")
end)
```

:::caution[MySQL cannot roll back DDL]
`CREATE TABLE`, `ALTER TABLE` and `DROP TABLE` are committed immediately by MySQL and MariaDB, even inside a transaction. If a migration has several statements and the third one fails, the first two **stay applied**. Fix the database by hand (or write an idempotent `up`, for example with `dropIfExists`) before running it again. One change per migration limits the problem.

On PostgreSQL, DDL is transactional: every statement of an `up` (or a `down`) goes in one transaction, and an error applies **none** of them.
:::

On PostgreSQL, this single transaction has three consequences:

- **timeout**: the whole step shares one timeout, twice `orvex_query_timeout`, instead of one timeout per statement. A step that chains several heavy operations (indexes on large tables) can exceed it while each statement alone would not;
- **locks**: every `ALTER TABLE` and every `CREATE INDEX` (`LOWER()` indexes included) locks its table until the final `COMMIT`. During the whole step, writes to that table wait, and reads too after an `ALTER TABLE`: server threads that query it during the resource start pile up behind the lock. Keep the index of a large table in a migration of its own;
- **statements refused inside a transaction**: `CREATE INDEX CONCURRENTLY`, `DROP INDEX CONCURRENTLY` or `VACUUM` passed through `schema:raw()` fail. Declare the migration with `transaction = false` then: its statements are sent one by one, as on MySQL, and an error leaves the earlier ones applied. Put a single statement in it.

```lua
{
    name = "myresource_004_concurrent_index",
    transaction = false,
    up = function(schema)
        schema:raw({ postgres = 'CREATE INDEX CONCURRENTLY IF NOT EXISTS "players_name_idx" ON "players" (LOWER("name"))' })
    end,
    down = function(schema)
        schema:raw({ postgres = 'DROP INDEX CONCURRENTLY IF EXISTS "players_name_idx"' })
    end,
}
```

`transaction = false` changes nothing on MySQL and MariaDB, where statements are already sent one by one.

### Rolling back migrations

```lua
CreateThread(function()
    local count = OrvexORM.rollback()
    print(count .. " migration(s) rolled back")
end)
```

`rollback()` reverts the **last batch of the resource that calls it** (its last `migrate()` call), newest first. Only the migrations this resource registers with `OrvexORM.migrations` are rolled back: another resource's migrations are never touched. If a `down` fails, its migration **stays recorded** with its original batch number, the next ones are not rolled back, and an error is raised, as with `migrate()`. When the `down` timed out or its outcome is unknown (`QUERY_TIMEOUT`, `COMMIT_UNKNOWN`, `DRIVER_UNRESPONSIVE`), the number is restored all the same, but the database may still run the `down`: the error reads `[OrvexORM] Rollback of migration '<name>' failed (N migration(s) rolled back before it): its down may still be running on the database server, check the schema before retrying: <cause>`. If that number cannot be restored, the error ends with `the batch of migration '<name>' could not be restored, set it back to N`. A row that cannot be claimed raises `[OrvexORM] migration '<name>' could not be claimed for rollback: <cause>`.

## The Schema Builder

In migrations, you have access to a **Schema Builder** to define your tables in a readable way.

### Creating a table

```lua
schema:create("players", function(t)
    t:id()                        -- INT UNSIGNED NOT NULL AUTO_INCREMENT (PK)
    t:string("name", 100)         -- VARCHAR(100)
    t:integer("money")            -- INT
    t:bigInteger("experience")    -- BIGINT
    t:float("rating")             -- FLOAT
    t:double("coordinates")       -- DOUBLE
    t:boolean("vip")              -- TINYINT(1)
    t:text("bio")                 -- TEXT
    t:json("inventory")           -- JSON
    t:date("birth_date")          -- DATE
    t:datetime("last_login")      -- DATETIME
    t:timestamp("created_at")     -- TIMESTAMP
end)
```

### Available column types

| Method | MySQL type | Description |
|---|---|---|
| `t:id(name?)` | `INT UNSIGNED AUTO_INCREMENT` | Auto-increment primary key (default: `"id"`) |
| `t:primaryString(name, length?)` | `VARCHAR(n) NOT NULL` | Text primary key (default: 60 characters) |
| `t:string(name, length?)` | `VARCHAR(n)` | Text (default: 255 characters) |
| `t:integer(name)` | `INT` | Integer |
| `t:bigInteger(name)` | `BIGINT` | Large integer |
| `t:float(name)` | `FLOAT` | Decimal number (single precision) |
| `t:double(name)` | `DOUBLE` | Decimal number (double precision) |
| `t:boolean(name)` | `TINYINT(1)` | True/false |
| `t:text(name)` | `TEXT` | Long text |
| `t:json(name)` | `JSON` | JSON data |
| `t:date(name)` | `DATE` | Date only |
| `t:datetime(name)` | `DATETIME` | Date and time |
| `t:timestamp(name)` | `TIMESTAMP` | Timestamp (auto `CURRENT_TIMESTAMP`) |
| `t:binary(name)` | `BLOB` | Binary data, written with `ORM.binary()` |

The types shown are MySQL's; the [Depending on the database](#depending-on-the-database) section gives PostgreSQL's.

On MySQL and MariaDB, the `BLOB` of `t:binary` holds at most 65,535 bytes (64 KiB): a larger value fails to write (`DATA_TOO_LONG`). For larger binary data, create the column with [raw SQL](#raw-sql), for example `schema:raw({ mysql = "ALTER TABLE files ADD content LONGBLOB", postgres = 'ALTER TABLE "files" ADD "content" BYTEA' })`. On PostgreSQL, `t:binary` creates a `BYTEA`, without this 64 KiB limit.

`t:string(name, length?, { caseSensitive = true })` creates a column compared with its letter case (`utf8mb4_bin` on MySQL and MariaDB), like an `exact_string` field: for tokens, licenses and hashes.

### Dropping a table

```lua
schema:drop("old_table")

-- Or in "safe" mode (does nothing if the table doesn't exist)
schema:dropIfExists("maybe_table")
```

### Modifying an existing table

```lua
schema:table("users", function(t)
    -- Add columns
    t:string("email", 255)
    t:boolean("verified")

    -- Drop a column
    t:dropColumn("old_column")

    -- Rename a column
    t:renameColumn("name", "full_name")

    -- Indexes and foreign keys (ADD INDEX / ADD CONSTRAINT)
    t:index("email")                         -- idx_email
    t:unique({ "email", "verified" })        -- uq_email_verified
    t:foreignKey("job_id", "jobs", "id", { onDelete = "SET NULL" })  -- fk_users_job_id
end)
```

Within one `table()` call, the `ALTER TABLE` statements are generated in this order: added columns, dropped columns, renames, **then** indexes, **then** foreign keys. An index or a foreign key can therefore target a column added or renamed in the same call. `t:id()` inside `table()` adds the column with `AUTO_INCREMENT PRIMARY KEY`.

### Indexes and foreign keys

| Method | Effect | Default name |
|---|---|---|
| `t:index(columns, name?, opts?)` | Plain index (`columns`: one name or an array) | `idx_<columns>` |
| `t:unique(columns, name?, opts?)` | Unique index | `uq_<columns>` |
| `t:foreignKey(column, refTable, refColumn, opts?)` | Foreign key; `opts.onDelete` / `opts.onUpdate` among `CASCADE` (default), `RESTRICT`, `SET NULL`, `NO ACTION`, `SET DEFAULT` | `fk_<table>_<column>` |
| `t:enum(name, values)` | `ENUM(...)` column | — |
| `t:timestamps()` | `created_at` and `updated_at` (`DATETIME NULL`, no default value). The ORM fills them in UTC; a row inserted with raw SQL (`rawExec`, Studio, external script) must provide them itself | — |
| `t:softDeletes()` | `deleted_at` (`DATETIME NULL`) | — |

They work in `schema:create()` as well as in `schema:table()`.

On MySQL, `t:unique("email")` creates an index named `uq_email`, while `Model.sync()` declares a field's uniqueness in the column (`UNIQUE`), and MySQL then names the index after the column (`email`). Keep it in mind if you drop the index by hand.

On PostgreSQL, `t:foreignKey` also creates a plain index on the foreign key column, named `<table>_<column>_fk_idx` (`CREATE INDEX IF NOT EXISTS`). MySQL and MariaDB (InnoDB) do this on their own; PostgreSQL does not, and without it every `ON DELETE CASCADE` and every `hasMany` or `belongsTo` lookup reads the whole child table. The index is skipped when the column already leads an index declared in the same `schema:create()` or `schema:table()` call: the primary key, a `unique` column or a `t:index`/`t:unique` that starts with it. `schema:table()` cannot see the indexes that already exist in the database, so it may add an index that duplicates one created by an earlier migration.

### Execution order

Each schema builder call (`create`, `table`, `drop`, `dropIfExists`, `raw`) adds its statements **in the order you call it**, and several `table()` calls in the same migration add up:

```lua
up = function(schema)
    schema:create("jobs", function(t) t:id() t:string("label") end)
    schema:table("users", function(t) t:integer("job_id") end)
    schema:table("users", function(t)
        t:foreignKey("job_id", "jobs", "id")  -- jobs already exists: created just before
    end)
    schema:raw("INSERT INTO jobs (label) VALUES ('unemployed')")
end
```

`t:renameColumn` generates `RENAME COLUMN`. MariaDB before 10.5.2 does not know it: the migration then reads the whole column definition (type, collation, default, comment, `ON UPDATE`) and goes through `CHANGE COLUMN`. A JSON column, which on MariaDB is a `LONGTEXT` with a `json_valid()` check, keeps that check under its new name. The migration runner asks the server version itself, once the first connection to the database is open: `ORM.ready()` is not needed for that, even at resource start. A generated column cannot be renamed this way: rename it by hand.

`schema:toSQL()` returns a copy of the statement list, handy to check a migration without running it.

### Raw SQL

If you need a special operation, you can add raw SQL:

```lua
schema:raw("ALTER TABLE users ADD INDEX idx_job (job)")
```

Raw SQL is not translated. If your resource runs on several databases, give one version per dialect; the key of the variant (`mariadb`) comes before the dialect's, and a table without SQL for the database in use is refused:

```lua
schema:raw({
    mysql = "UPDATE `users` SET `vip` = 0 WHERE `vip` IS NULL",
    postgres = 'UPDATE "users" SET "vip" = FALSE WHERE "vip" IS NULL',
})
```

## Depending on the database

Migrations and `sync()` write the DDL of the database of the connection string. On PostgreSQL:

| Schema Builder | PostgreSQL |
|---|---|
| `t:id()` | `INTEGER GENERATED BY DEFAULT AS IDENTITY` (primary key) |
| `t:integer(name, { unsigned = true })` | `INTEGER` with `CHECK (col >= 0)` |
| `t:boolean(name)` | `BOOLEAN` (default `FALSE`) |
| `t:json(name)` | `JSONB` |
| `t:datetime(name)` | `TIMESTAMP` |
| `t:timestamp(name)` | `TIMESTAMPTZ` |
| `t:enum(name, values)` | `VARCHAR` with `CHECK (col IN (...))`, which respects the letter case |
| `t:binary(name)` | `BYTEA` |

- **Indexes and letter case**: a `string` field is compared without case on PostgreSQL (`LOWER(col) = LOWER(?)`). An index or a unique constraint on a `string` column (outside the primary key) is therefore built on `LOWER(col)`: `License:A` and `license:a` are a duplicate, as on MySQL. To index an existing column, the migration reads its type from the database; for a column created or added earlier in the same step (`schema:create()` then `schema:table()`, or two `schema:table()` calls), it takes the declared type. `{ caseSensitive = true }` on `t:string()`, `t:index()` or `t:unique()` keeps the index on the column itself. When one call declares both a `LOWER(col)` index and a `caseSensitive` one on the same columns, the second gets `_cs_` in its default name (`<table>_<columns>_cs_idx` or `_cs_key`) so that `IF NOT EXISTS` does not skip it.
- **Index names**: they are global to a PostgreSQL schema, hence the default names `<table>_<columns>_idx` and `<table>_<columns>_key`. A name that is too long (over 63 bytes) is shortened with a hash; a name you give that is too long is refused. Two tables can spell the same name (`a_b` with column `c`, `a` with column `b_c`): the migration runner and `Model.sync()` read who owns the name, and the later index gets a hash suffix (`a_b_c_1f2e3d4c_key`). A name you give that is already used by another index is refused. Before 2.0.0, such an index was skipped without an error: the next `Model.sync()` creates the missing unique index, and raises if the table already holds duplicates.
- **Foreign key indexes**: `t:foreignKey` adds a plain index `<table>_<column>_fk_idx` on the column, unless an index from the same call already starts with it (see [Indexes and foreign keys](#indexes-and-foreign-keys)).
- **Tracking table**: `orvex_migrations` is created with each database's DDL; its contract does not change (unique name, resource, batch, `finished`). On PostgreSQL, `CREATE TABLE IF NOT EXISTS` can fail when two resources create the table at the same moment: the statement is then sent once more, and finds the table. The same goes for the tables and indexes of `Model.sync()`.
- **Reading back**: `ORM.introspect()` and `ORM.fromTable()` read as `exact_string` a text column covered by a plain unique index (without `LOWER`), such as the one of `{ caseSensitive = true }`: the index respects the letter case, so does the model. On MySQL, the `utf8mb4_bin` collation gives that type.
- **Atomicity**: see [When a migration fails](#when-a-migration-fails).

## Full examples

### Typical FiveM server

```lua
OrvexORM.migrations({
    {
        name = "myresource_001_create_users",
        up = function(schema)
            schema:create("users", function(t)
                t:primaryString("identifier", 60)
                t:integer("money")
                t:string("job")
                t:json("position")
                t:json("inventory")
                t:timestamp("created_at")
            end)
        end,
        down = function(schema)
            schema:drop("users")
        end,
    },
    {
        name = "myresource_002_create_vehicles",
        up = function(schema)
            schema:create("vehicles", function(t)
                t:id()
                t:string("owner", 60)
                t:string("plate", 10)
                t:string("model")
                t:integer("fuel")
                t:json("mods")
            end)
        end,
        down = function(schema)
            schema:drop("vehicles")
        end,
    },
    {
        name = "myresource_003_create_roles",
        up = function(schema)
            schema:create("roles", function(t)
                t:id()
                t:string("name", 50)
            end)
            schema:create("user_roles", function(t)
                t:id()
                t:string("user_id", 60)
                t:integer("role_id")
            end)
        end,
        down = function(schema)
            schema:drop("user_roles")
            schema:drop("roles")
        end,
    },
})

-- On server startup
CreateThread(function()
    OrvexORM.migrate()
end)
```

### Adding a column later

```lua
OrvexORM.migrations({
    -- ... previous migrations ...
    {
        name = "myresource_004_add_email_to_users",
        up = function(schema)
            schema:table("users", function(t)
                t:string("email", 255)
            end)
        end,
        down = function(schema)
            schema:table("users", function(t)
                t:dropColumn("email")
            end)
        end,
    },
})

CreateThread(function()
    OrvexORM.migrate() -- Only migration 004 is executed
end)
```

## How it works internally

1. OrvexORM creates an `orvex_migrations` table to track applied migrations, with the database's DDL (MySQL, MariaDB or PostgreSQL)
2. When you call `OrvexORM.migrate()`, it compares your migrations with those already applied
3. New migrations are executed in order; the statements of each `up` are sent in call order
4. A migration's tracking row is written right before its `up`, to reserve it; if a statement of the `up` fails, the row is deleted and `migrate()` raises an error. If the row cannot be written, the migration is not run and `migrate()` raises an error. Once the `up` has ended, the row is marked `finished`
5. Each batch of migrations receives a "batch" number and the resource name (useful for rollback)
6. `OrvexORM.rollback()` only reverts the last batch of the resource that calls it: each row is claimed (batch made negative), then the `down` runs, then the row is deleted

`OrvexORM.migrate()` and `rollback()` use the current resource's name (`GetCurrentResourceName()`). The low-level module accepts an explicit name: `OrvexMigration.migrate(migrations, adapter, resource?)` and `OrvexMigration.rollback(migrations, adapter, resource?)`.

:::caution[In production]
Migrations modify your database structure. Always make a **backup** before applying migrations in production. And test your migrations on a development server first!
:::
