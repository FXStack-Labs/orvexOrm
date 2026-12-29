---
sidebar_position: 3
slug: /migration-2.0
title: "Upgrading from OrvexORM 1.x to 2.0 — FiveM Lua ORM"
sidebar_label: "Upgrade to 2.0"
description: "Migration guide from OrvexORM 1.x to 2.0: FXServer and Node 22 requirements, removing oxmysql, convars, TLS, types, results, raw SQL, API, case, relations and moving to PostgreSQL."
---

# Upgrade to 2.0

OrvexORM 2.0 connects to the database by itself, without oxmysql or mysql-async, and adds PostgreSQL, interactive transactions and typed errors. Model code changes little, but several behaviours change. Read this whole guide before upgrading a production server, and test on a copy of the database first.

## In short

| Topic | 1.x | 2.0 |
|---|---|---|
| Driver | oxmysql or mysql-async, detected on the first call | Driver built into `orvexorm` |
| Requirements | FiveM, Lua 5.4 | FXServer 12913 or later, Node 22 |
| Databases | MySQL, MariaDB | MySQL 8+, MariaDB 10.4+, PostgreSQL 14+ |
| Setting | `mysql_connection_string` (read by oxmysql) | `orvex_connection_string`, falls back to `mysql_connection_string` |
| Remote database | Clear text accepted | TLS required |
| SQL error | `nil` or an error, depending on the driver | Raised error, with a stable `code` |
| `update` / `delete` | Changed rows (oxmysql) | Matched rows |
| BLOB | Byte array | Binary Lua string |
| `@name` parameters | Accepted | Refused |
| Several statements in one | Depending on `multipleStatements` | Refused |
| Read then write in a transaction | Impossible | `OrvexORM.interactive` |

## 1. Requirements

OrvexORM 2.0 needs **FXServer 12913 or later**, with its **Node 22** runtime. The manifest declares it (`node_version '22'`, `dependencies { '/server:12913' }`): on an older server, the resource does not start.

If you cannot update FXServer, stay on 1.x: the `v1.3.0` tag is the last version for older servers.

The driver ships already built (`dist/orvex-driver.js`): nothing to install, no Bun or npm on your server.

## 2. Removing oxmysql (if nothing else uses it)

```cfg title="server.cfg"
# 1.x
ensure oxmysql
ensure orvexorm

# 2.0
ensure orvexorm
```

If other resources still need oxmysql (ESX, QBCore, Qbox), keep it: the two live side by side. There are then **two connection pools**: check that the database's `max_connections` covers both (10 connections by default for OrvexORM, see `poolSize`).

A transaction cannot mix oxmysql and OrvexORM: each has its own connections.

`orvexorm` no longer needs to start after a MySQL library. It only has to start before the resources that import it, otherwise their calls fail with `DRIVER_NOT_LOADED`.

## 3. Convars

| 1.x (oxmysql) | 2.0 |
|---|---|
| `mysql_connection_string` | `orvex_connection_string`, falls back to `mysql_connection_string` |
| `mysql_transaction_isolation_level` | `orvex_transaction_isolation_level`, falls back to `mysql_transaction_isolation_level` |
| `orvex_query_timeout` (mysql-async only) | `orvex_query_timeout`, for every query |
| — | `orvex_transaction_timeout`, `orvex_boot_wait_ms`, `orvex_slow_query_ms` |
| `mysql_slow_query_warning`, `mysql_debug`, `mysql_ui`, `mysql_log_size` | No effect |

A connection string that worked with oxmysql usually works as is. To check:

- in a URL, the password is percent-decoded: a literal `%` is written `%25`; a password that holds both `@` and `/` must write them `%40` and `%2F`;
- the `multipleStatements`, `charset`, `namedPlaceholders` options and the other mysql2 options are ignored, with a warning (`charset=utf8mb4` excepted: it is what the driver always uses);
- write the convar with `set`, never `setr` or `sets`, which publish the value.

Everything is detailed in [Connection and TLS](/docs/guides/connection).

## 4. TLS for a remote database

In 1.x, oxmysql only enabled TLS when asked. In 2.0, a database that is not on `localhost`, `127.0.0.1`, `::1` or a local socket **must** accept TLS, and its certificate is verified. A database in another Docker container, on the local network or behind a private IP is concerned.

If your server starts with `TLS_REQUIRED`, `TLS_UNAVAILABLE` or `TLS_CERT_INVALID`:

- enable TLS on the database ([how to](/docs/guides/connection#enabling-tls-on-the-server));
- for a self-signed certificate, add `?sslmode=verify-ca&sslrootcert=certs/ca.pem`;
- if the database runs on the same machine, connect through `127.0.0.1`.

## 5. Returned types

| Column | 1.x (oxmysql) | 2.0 |
|---|---|---|
| `TINYINT(1)`, `BIT(1)` | boolean | boolean (unchanged) |
| `BLOB`, `BINARY` | byte array | binary Lua string |
| `BIGINT` beyond 2^53 | depends on the driver | string |
| `DECIMAL` | string | string (unchanged) |
| `DATETIME`, `DATE`, `TIMESTAMP` | milliseconds | milliseconds (unchanged), `local` time zone by default |

To write binary, wrap the value: `OrvexORM.binary(bytes)`. A Lua integer outside ±2^53 (Discord, Steam64) is sent as a string.

Models still read dates back as `"YYYY-MM-DD HH:MM:SS"` strings (see point 9). For a model to read a date back as it is stored, keep the `timezone=local` option, the default. The `timezone` option only changes how a date without a time zone becomes milliseconds, and the session time zone: `TimeZone` on PostgreSQL (so `NOW()` and `timestamptz` values), `time_zone` on MySQL and MariaDB (so `NOW()`, `CURRENT_TIMESTAMP` and `DATETIME` columns with `DEFAULT CURRENT_TIMESTAMP`, which switch to UTC time with `timezone=utc`). With `timezone=utc` on a machine that is not in UTC, every model date would come back shifted by the machine's offset, and that shift would be written to the database on the next save.

## 6. Results and errors

- **`update` and `delete` count matched rows**, no longer changed rows: `User.update({ money = 100 }, where)` returns `1` even if `money` was already `100`. Code that tested `== 0` to know whether the value changed must read the row again. `ORM.raw` returns `changedRows` on MySQL and MariaDB for that case.
- **`insertId = 0` becomes `nil`**: on a table without `AUTO_INCREMENT`, a `create` without the primary key gives an instance without an id. An `update` or `delete` on that instance raises `<method>(): the instance has no 'id' value`: provide the key in the data.
- **Errors are raised**, no longer returned as `nil`. A driver error is a table with a stable `code`; `tostring(err)` gives `[OrvexORM] CODE: message`. Compare `err.code` (or `OrvexDriver.errorCode(err)`), never the text. See [Error codes](/docs/guides/errors).
- **A result of more than 10,000 rows raises `RESULT_TOO_LARGE`** (`maxRows` option). oxmysql had no limit. Paginate large reads (`paginate`, `chunkById`), or raise `maxRows` in the connection string if a read really needs it.
- `OrvexORM.transaction` keeps its `(success, partiallyCommitted, cause)` return, and `partiallyCommitted` is always `false`: the driver is atomic. The cause reads `query N failed: CODE: message`.

## 7. Raw SQL

- **Named parameters refused**: `OrvexORM.raw("... WHERE id = @id", { ["@id"] = 1 })` raises an error. Write `OrvexORM.raw("... WHERE id = ?", { 1 })`.
- **Several statements in one refused**: split `"UPDATE ...; UPDATE ..."` into two calls, or put them in an `OrvexORM.transaction`.
- **Typed parameters**: an integer goes as an integer, a decimal as a float. `LIMIT ?` with `10.5` is refused by the database.
- **`BEGIN`, `COMMIT`, `ROLLBACK`, `LOCK TABLES` refused** in `OrvexORM.raw`: use `OrvexORM.transaction` or `OrvexORM.interactive`.
- **On PostgreSQL**: `?` is numbered as `$n` by the driver, `??` writes a literal `?`; MySQL functions are not translated; `OrvexORM.rawExec("INSERT ...")` returns `nil`, write `INSERT ... RETURNING id` to get the id.

## 8. API

- **Custom driver**: `OrvexAdapter.new(driver)` still expects `execute` and `scalar`, plus `run(sql, params, opts)` for `adapter:run()`. `transaction` is still needed for transactions, unless `{ allowNonAtomicTransactions = true }`. A driver whose statement may have been applied despite the error (timeout, unknown commit) must raise `OrvexDriver.newError("QUERY_TIMEOUT", message)` or `"COMMIT_UNKNOWN"`.
- **Removed**: the `OrvexMySQLDriver` global (the old AutoDriver), `Helpers.quoteId`, `Helpers.quoteColumnList`, `Helpers.quoteLiteral` and `Helpers.placeholders`. Identifiers go through the dialect: `OrvexORM.getAdapter().dialect:quoteId(name)`.
- **`OrvexORM.introspect` and `OrvexORM.fromTable`** read `information_schema` and return a normalized shape, the same on the three databases. A `utf8mb4_bin` column becomes `exact_string`, a MariaDB JSON becomes `json`, only `tinyint(1)` (signed or not) and `bit(1)` become `boolean` (a wider `bit(n)` no longer does). `fromTable` refuses a composite primary key without `opts.primaryKey`.
- **Studio**: `GET /api/tables/:t/schema` returns that normalized shape instead of `DESCRIBE` rows. A custom `studio.html` must be adapted.
- **`orvex_query_timeout`** applies to every query (60 s by default), no longer only under mysql-async.
- **Threads**: every database call must run in a thread, an event or command handler (`THREAD_REQUIRED` otherwise), as in 1.x.
- **New**: `OrvexORM.ready()`, `OrvexORM.dialect()`, `OrvexORM.serverInfo()`, `OrvexORM.interactive()`, `OrvexORM.binary()`, `OrvexORM.getAdapter()`. See [ORM](/docs/api/orm).

## 9. Changes already made in development versions

These changes of the main branch also arrive with 2.0. The [CHANGELOG](https://github.com/FXStack-Labs/orvexOrm/blob/main/CHANGELOG.md) gives the details:

- **Prefix**: every library error starts with `[OrvexORM]`.
- **Empty `where` refused**: `find({})`, `exists({ discord = nil })`... raise `empty where`. Without an argument, these methods stay unfiltered.
- **`where` value types checked**: `where({ code = 0 })` on a `string` field raises an error.
- **Raw parameters and write values checked**: a table, a function, `nil`, `NaN` or an array with a hole raise an error. A `NULL` is written with `OrvexORM.NULL` in a write, or spelled out in raw SQL.
- **Dates read back as strings**: a model `date`, `datetime` or `timestamp` column comes back as `"YYYY-MM-DD[ HH:MM:SS]"`, no longer as a number.
- **`t:timestamps()`** no longer sets a default value: a row inserted in raw SQL provides `created_at` and `updated_at`.
- **Writes**: `createMany`, `Model.sync()` and a write without a result raise an error; so does `update()` without a column, and `include` of an unknown relation.
- **Upsert**: the primary key is no longer rewritten, a `softDelete` model is restored, and `conflict` must be an array.
- **Migrations**: the tracking row is written before `up`, two concurrent `migrate()` never run the same migration twice, and a timeout or an unknown commit keeps the reservation.
- **Aggregates**: `min()` and `max()` only convert canonical decimals; `sum`, `avg`, `min` and `max` on a grouped query work on the returned rows.
- **Relations**: in `whereHas` towards the same table, the related table is named `orvex_rel`.
- **Studio**: `Host` header checked (`orvex_studio_host`), HTTP methods limited, periodic tokens refused, `404` on a missing row, full primary key required, errors without the database text.

## 10. Case and relations

- **On PostgreSQL, a `string` field compares without case** (`LOWER()`, `ILIKE`), as on MySQL. Tokens, API keys, hashes and licenses whose case matters must be declared `exact_string`, on every database.
- **Typed relation callbacks**: in `whereHas`, `include` and `countByRelation`, a value is checked against the type of the related model's field. `q:where("user_id", "5")` on a `number` field raises `expected number, got string`: pass `5`.
- **Upsert `conflict`**: a non-empty array of columns. On MySQL and MariaDB the target is not enforced (any unique key triggers the update): never pass a key that came from a client.
- **Instance without an id**: an instance created without an id (table without `AUTO_INCREMENT`) cannot be updated without an explicit key (see point 6).

## 11. Moving from MySQL to PostgreSQL

Nothing forces you to: MySQL and MariaDB stay fully supported. To switch database, change the start of the connection string, migrate the data with a dedicated tool, then read [Moving from MySQL to PostgreSQL](/docs/guides/databases#moving-from-mysql-to-postgresql). In short:

- the ORM translates its own SQL (models, builder, relations, migrations), not your raw SQL;
- a unique `string` column gets a `UNIQUE (LOWER(col))` index;
- an `enum` becomes `VARCHAR` + `CHECK (col IN (...))` and respects case, whereas the MySQL `ENUM` accepts any case;
- a text primary key is case-sensitive;
- accents count on PostgreSQL.

## 12. Going back to 1.3.0

If a regression shows up in production after the upgrade, you can go back to 1.3.0 on MySQL or MariaDB. Prepare this before upgrading: doing it during the incident is much riskier.

### Before upgrading to 2.0

- Back up the database (`mysqldump --single-transaction` or your host's tool) right before the upgrade, and keep the 1.3.0 `orvexorm` folder and your 1.x `server.cfg` aside.
- Also keep your 1.x connector (oxmysql or mysql-async) in `resources/`, even stopped.
- Write down the migrations you add after the upgrade: they are what makes going back harder.

### What breaks when going back

Your resources' code written for 2.0 does not run as is on 1.3.0:

- **APIs missing from 1.3.0**: `OrvexORM.ready()`, `OrvexORM.interactive()` and `tx:model`, `Builder:lockForUpdate()`, `OrvexORM.binary()`, `OrvexORM.dialect()`, `OrvexORM.serverInfo()`, `OrvexORM.getAdapter()`, `OrvexDriver.errorCode()`, the `exact_string` field type, `t:binary()`, `schema:raw({ mysql = …, postgres = … })` and `transaction = false` on a migration. Code that uses them fails on 1.3.0.
- **Errors**: 2.0 raises an error with a stable `code` where 1.x often returned `nil`. A `pcall` that reads `err.code` no longer finds a code.
- **Values read**: BLOB, `DECIMAL` and large `BIGINT` come back in the 1.x connector's form (byte array, numbers), no longer as strings. A model's dates come back as milliseconds, no longer as a `"YYYY-MM-DD HH:MM:SS"` string.
- **`update` and `delete`** count changed rows again (depending on the connector), not found rows.
- **Configuration**: 1.3.0 reads neither `orvex_connection_string` nor the other `orvex_*` convars. It goes through the 1.x connector and its `mysql_connection_string`.
- **TLS**: with a remote database, 1.3.0 no longer enforces TLS. The 1.x connector decides, and a `mysql_connection_string` without SSL options connects in clear text or without checking the certificate. Enable TLS in the connector's string, with certificate verification, before going back.
- **Security**: 1.3.0 no longer gets security fixes. Those of 2.0 will not be backported, in particular:
  - password masking in the log, with a quadratic cost: a value sent by a client and repeated in a logged error can block the Lua thread for several seconds;
  - cache table detection, done on the whole key (parameters included) with a quadratic pattern: a crafted value costs seconds of CPU on each lookup while the cache is on;
  - the global cache shared across adapters: two models with the same name on two databases can receive each other's rows.

  Details are in the [Security section of 2.0.0](https://github.com/FXStack-Labs/orvexOrm/blob/v2.0.0/CHANGELOG.md#s%C3%A9curit%C3%A9) of the CHANGELOG. Keep this rollback as short as possible.

### Data and `orvex_migrations`

Data written by 2.0 reads back in 1.3.0: same tables, same columns. The `orvex_migrations` table only has one more column in 2.0, `finished`, which has a default value: 1.3.0 ignores it and takes over the history without conversion.

Three cases to check before going back:

- A row with a negative or zero `batch` comes from an interrupted 2.0 rollback. 1.3.0 would count it as applied without being able to undo it. Find them with `SELECT name, resource, batch FROM orvex_migrations WHERE batch <= 0;` and settle them under 2.0 (run `OrvexORM.rollback()` or `OrvexORM.migrate()` again) before switching versions.
- A row whose `finished` is `0` comes from a migration that did not reach its end. 1.3.0 would count it as applied. Find them with `SELECT name, resource FROM orvex_migrations WHERE finished = 0;` and settle them first (see [Migrations run at the same time](/docs/guides/migrations#migrations-run-at-the-same-time)).
- A migration written with a 2.0 API (`t:binary`, per-dialect `schema:raw`, `transaction = false`) stays marked as applied: 1.3.0 does not replay it, but its `down` would fail. Roll it back under 2.0 (`OrvexORM.rollback()`) if you must be able to undo it on 1.3.0, or remove it from your resource's migration list and keep its tables.

### Steps

1. Check `orvex_migrations` as above, still on 2.0.
2. Stop the server.
3. Replace the `resources/orvexorm` folder with the one of the 1.3.0 release (tag `v1.3.0`).
4. In `server.cfg`, put your connector back before `orvexorm`, with its string written with `set` (never `setr` or `sets`):

```cfg title="server.cfg"
set mysql_connection_string "mysql://user:password@127.0.0.1/fivem"
ensure oxmysql
ensure orvexorm
```

5. Bring your resources' code back to its 1.x version (see "What breaks when going back").
6. Restart, then test the screens that write to the database. Meanwhile, read the [1.3.0 documentation](/docs/1.3.0/introduction).

### PostgreSQL

1.3.0 only talks to MySQL and MariaDB. A database moved to PostgreSQL has no direct way back: stay on 2.0, or copy the data back to MySQL before going back (export, import, then the steps above).

## Checklist

1. FXServer 12913 or later, Node 22.
2. `ensure orvexorm` before the resources that import it; `ensure oxmysql` removed if no longer used.
3. `set orvex_connection_string "..."` (or `mysql_connection_string` kept).
4. Remote database: TLS enabled and a suitable `sslmode`.
5. `OrvexORM.ready()` before `OrvexORM.migrate()`.
6. Search your code for: `@` in raw SQL, statements separated by `;`, `== 0` tests on `update`, BLOB reads, `pcall`s that compare an error text.
7. Secret fields declared `exact_string`.
8. Full test on a copy of the database.
9. Database backup taken right before the upgrade, and the way back to 1.3.0 prepared (section 12).
