---
sidebar_position: 2
title: "MySQL, MariaDB and PostgreSQL — FiveM Lua ORM"
sidebar_label: "Databases"
description: "The three databases of OrvexORM 2.0 (MySQL, MariaDB, PostgreSQL): versions, types returned to Lua, what stays the same, the differences to know and moving from MySQL to PostgreSQL."
---

# Databases

OrvexORM 2.0 runs on three databases, with the same Lua code. Models, the query builder, relations, transactions, migrations and the Studio write the SQL of the database picked by the [connection string](/docs/guides/connection).

## Supported versions

| Database | Versions | Dialect | Tested in CI on |
|---|---|---|---|
| MySQL | 8.0 or later | `mysql` | 8.0 and 8.4 |
| MariaDB | 10.4 or later (XAMPP included) | `mysql` | 10.4 and 11.4 |
| PostgreSQL | 14 or later | `postgres` | 14 and 17 |

MySQL and MariaDB share the same dialect. The real engine (`flavor`), read when connecting, only matters for DDL: for example, MariaDB before 10.5.2 does not know `RENAME COLUMN`, and the migration then goes through `CHANGE COLUMN`.

`OrvexORM.dialect()` returns `"mysql"` or `"postgres"` without touching the database; after `OrvexORM.ready()`, `OrvexORM.serverInfo()` also gives `flavor` and `serverVersion`.

## What is the same everywhere

- **Bound parameters**: every value travels apart from the SQL, never interpolated. SQL is written with `?`; on PostgreSQL the driver numbers them as `$1…$n` itself.
- **Matched rows**: `update` and `delete` return the number of rows that match the condition, even when their value does not change. The number of rows actually changed is in `changedRows` (MySQL and MariaDB only, `nil` on PostgreSQL).
- **Case-insensitive search**: `LIKE` and equality on a `string` field ignore case, as the default MySQL collations do. An `exact_string` field keeps case everywhere. See [Models](/docs/guides/models#string-or-exact_string).
- **`NULL` ordering**: first in `ASC`, last in `DESC`, as in MySQL.
- **Errors**: the same [error codes](/docs/guides/errors) on the three databases (`UNIQUE_VIOLATION`, `DEADLOCK`...).
- **Transactions**: `OrvexORM.transaction` is atomic, and an [interactive transaction](/docs/guides/transactions#interactive-transactions) is aborted at the first error, on the three databases.

## Types returned to Lua

What the driver returns, before the models decode it:

| MySQL / MariaDB | PostgreSQL | Lua value |
|---|---|---|
| `TINYINT`, `SMALLINT`, `MEDIUMINT`, `INT`, `YEAR` | `int2`, `int4` | number |
| `BIGINT` | `int8` | number up to 2^53, string beyond |
| `TINYINT(1)`, `BIT(1)` | `bool` | boolean |
| `FLOAT`, `DOUBLE` | `float4`, `float8` | number |
| `DECIMAL` | `numeric` | string (no precision lost) |
| `DATETIME`, `TIMESTAMP`, `DATE` | `timestamp`, `timestamptz`, `date` | number of milliseconds |
| `TIME` | `time` | string |
| `JSON` | `json`, `jsonb` | string (a model `json` field decodes it) |
| text, `ENUM`, `SET` | `text`, `varchar`, `uuid` | string |
| `BLOB`, `BINARY` | `bytea` | binary Lua string |
| `NULL` | `NULL` | missing key (`nil`) |

- **Dates**: a date without a time zone is read in the zone of the `timezone` option (`local` by default, as in 1.x). A model turns these milliseconds into a `"YYYY-MM-DD HH:MM:SS"` string; `OrvexORM.raw` leaves them as numbers. Between 31 October 1966 and 3 March 1973, a model reads them as seconds and returns another date: a known limit, described in the reference of `ORM.model`. On PostgreSQL, `infinity` and dates beyond the year 275760 come back as strings.
- **Large integers**: a Lua integer outside ±2^53 (Discord, Steam64 identifier) is sent as a string so it is not rounded. Keep these identifiers as strings in your code. Compared with a `BIGINT` column (`WHERE id = ?`, in a read, update or delete), that string does point to the one row meant: a conformance test checks it on MySQL 8.0 and 8.4 and MariaDB 10.4 and 11.4, with and without an index.
- **Binary**: raw bytes do not cross the FiveM bridge intact. To write binary, wrap the value: `OrvexORM.binary(bytes)`. On read, you get a binary Lua string.

## The differences to know

### Case and accents

- MySQL and MariaDB also ignore **accents** (`é` = `e`) with their default collations; PostgreSQL does not. The ORM does not erase this difference.
- On PostgreSQL, a text **primary key** stays case-sensitive: `find({ identifier = "License:A" })` does not find `license:a`.
- An `enum` created by a migration becomes `VARCHAR` + `CHECK (col IN (...))` on PostgreSQL and respects case, whereas the MySQL `ENUM` accepts any case.

### Upsert

On MySQL and MariaDB, `ON DUPLICATE KEY UPDATE` reacts to **any** unique key; on PostgreSQL only the `conflict` target counts (the primary key by default). Never pass a key that came from a client to an `upsert`. Details in [CRUD](/docs/guides/crud#modelupsertdata).

### Raw SQL

The ORM translates its own SQL, not yours. In `OrvexORM.raw`, `whereRaw`, `tx:addRaw` or `tx:query`:

- functions specific to one database are not translated (`JSON_EXTRACT`, `IFNULL`, `NOW()` versus `->>`, `COALESCE`, `now()`...);
- on PostgreSQL, an unquoted identifier is lower-cased: `"Players"` and `Players` name two different tables;
- on PostgreSQL, an `INSERT` only returns its id with `RETURNING`: `OrvexORM.rawExec("INSERT ... RETURNING id", params)`;
- on PostgreSQL, `??` writes a literal `?`, for the `jsonb` operators `?`, `?|` and `?&`: `whereRaw("data ?? ?", { "key" })`;
- `UPDATE ... LIMIT` and `DELETE ... LIMIT` do not exist on PostgreSQL.

### What is refused

- **Several statements in one** (`SELECT 1; SELECT 2`): refused on the three databases.
- **Named parameters** (`{ ["@id"] = 1 }`): refused; use `?` and an array.
- **`BEGIN`, `COMMIT`, `ROLLBACK`, `SAVEPOINT`, `LOCK TABLES`** in a plain query: `STATEMENT_UNSUPPORTED`. Connections are shared between resources: go through `OrvexORM.transaction` or `OrvexORM.interactive`.
- **`LOAD DATA LOCAL INFILE`** and **`COPY`**: refused.
- After a statement that changes the connection (`SET`, `USE`, temporary table, `GET_LOCK`, `LISTEN`, `pg_advisory_lock`...), the connection is closed instead of going back to the pool: its state never leaks to another resource. A comment or a quoted name (`GET_LOCK/**/(`, `"pg_advisory_lock"(1)`) does not hide the call.

### Typed parameters

On MySQL and MariaDB, values are sent with their type: a Lua integer as an integer, a decimal as a float, a boolean as a boolean. On PostgreSQL, values are sent as text with no type, and the server infers the type from where the `?` stands (the column it is compared with or written to); only binary goes as `bytea`. In raw SQL where nothing gives the type (`SELECT ?`, an expression), a number therefore comes back as a string: write the type yourself, `CAST(? AS integer)`. `LIMIT ?` with `10.5` is refused by the database, and `NaN` or infinity by the ORM. On PostgreSQL, a `0` or `1` compared with a `boolean` field becomes a boolean.

### DDL

On PostgreSQL, DDL is transactional: all the statements of a migration succeed or none does. On MySQL and MariaDB, each `CREATE` or `ALTER` is committed at once. See [Migrations](/docs/guides/migrations#depending-on-the-database).

On PostgreSQL, `t:foreignKey` also indexes the foreign key column (`<table>_<column>_fk_idx`), as InnoDB does on its own on MySQL and MariaDB. See [Indexes and foreign keys](/docs/guides/migrations#indexes-and-foreign-keys).

### Ids you choose yourself

On MySQL and MariaDB, inserting a row with an explicit `id` moves the `AUTO_INCREMENT` counter past it. PostgreSQL does not: its sequence keeps counting from where it was, and a later `create` without an `id` fails with `UNIQUE_VIOLATION` once it reaches a value already used. After inserting rows with their `id` (an import, a seed), set the sequence yourself:

```lua
OrvexORM.raw([[SELECT setval(pg_get_serial_sequence('users', 'id'), (SELECT MAX(id) FROM users))]])
```

## Moving from MySQL to PostgreSQL

What the ORM covers with no change to your code:

- models, the query builder, relations, `OrvexORM.transaction` and `OrvexORM.interactive`;
- migrations written with the Schema Builder and `Model.sync()` (types, indexes, foreign keys);
- case-insensitive search on `string` fields, with a `UNIQUE (LOWER(col))` index created for unique `string` columns.

What you must adapt:

1. **Raw SQL**: functions, `RETURNING` for ids, quoted identifiers, `LIMIT` in `UPDATE`/`DELETE` (see above). A raw SQL migration can give both versions: `schema:raw({ mysql = "...", postgres = "..." })`.
2. **Tokens and secrets**: declare them `exact_string`, otherwise they compare without case.
3. **Text primary keys and `enum`s**: case-sensitive on PostgreSQL.
4. **The data**: the ORM does not copy one database into another. Use a dedicated tool (pgloader, for example), then check the types (`TINYINT(1)` becomes `boolean`, `DATETIME` becomes `timestamp`).
5. **Other resources**: a framework that keeps its own MySQL connector stays on MySQL; only the resources that go through OrvexORM change database.
