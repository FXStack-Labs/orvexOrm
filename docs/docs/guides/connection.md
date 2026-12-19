---
sidebar_position: 1
title: "Database connection, TLS and convars — FiveM Lua ORM"
sidebar_label: "Connection and TLS"
description: "Configure how OrvexORM 2.0 connects to MySQL, MariaDB or PostgreSQL: connection string, local and remote TLS, self-signed certificate, pool, timeouts, socket, XAMPP and convars."
---

# Connection and TLS

OrvexORM 2.0 connects to the database by itself, with its own driver: it needs no other database resource ([Migrating to 2.0](/docs/migration-2.0) covers the move from 1.x). Everything is set in `server.cfg`, with a connection string and a few convars.

## The connection string

The driver reads the `orvex_connection_string` convar. When it is empty, it reads `mysql_connection_string`, the one most FiveM servers already have for oxmysql or mysql-async: a server that already has it keeps its configuration. {/* legacy-driver: compat 1.x */}

```cfg title="server.cfg"
set orvex_connection_string "mysql://fivem:password@127.0.0.1/fivem"
```

The start of the URL picks the database:

| URL start | Database | Default port |
|---|---|---|
| `mysql://` | MySQL 8.0 or later, or MariaDB 10.4 or later | 3306 |
| `mariadb://` | MariaDB 10.4 or later (same dialect as `mysql://`) | 3306 |
| `postgres://` or `postgresql://` | PostgreSQL 14 or later | 5432 |

The driver reads the real engine when it connects: a `mysql://` that points at MariaDB (XAMPP, for example) works with no other setting. `OrvexORM.dialect()` returns `"mysql"` or `"postgres"` from the string, without touching the database.

When both convars are empty, every call fails with `CONFIG_MISSING`. A malformed string gives `CONFIG_INVALID`, with the position and the name of the faulty key, never its value.

:::danger[`set`, never `setr` or `sets`]
Always write `set orvex_connection_string ...`. `setr` sends the value to **every connected player**, and `sets` publishes it in the server list: your password would be public. The same rule applies to `orvex_studio_token`.
:::

### URL form

```
scheme://user:password@host:port/database?option=value&option=value
```

- The password is percent-decoded: a `%` is written `%25`, an `@` `%40`, a `/` `%2F`, a `?` `%3F` (the options start at the first `?`, so an unencoded `?` cuts the password). When an `@` follows the first `?`, a refusal of the string ends with that hint, and an unknown option that holds an `@` gets a warning; see [Troubleshooting](./troubleshooting.md#the-connection-string-is-refused). A password that holds both an unencoded `@` and `/` is refused as ambiguous.
- A user without a password is written `mysql://root@localhost/fivem`.
- An IPv6 address goes between brackets: `postgres://app:pw@[::1]/game`.
- A local socket goes through `socketPath`, or through `host` followed by an absolute path:

```cfg
set orvex_connection_string "mysql://fivem:pw@localhost/fivem?socketPath=/var/run/mysqld/mysqld.sock"
set orvex_connection_string "postgres://fivem:pw@/fivem?host=/var/run/postgresql"
```

A socket never goes through TLS, so it must stay local. On Windows, a path that starts with two slashes (`//server/pipe/MySQL`) reaches another machine and is refused; the local named pipe is written `//./pipe/MySQL`, with a single name after `//./pipe/`: no `/`, no `\`, and not `.` or `..`, even percent-encoded. Otherwise Windows could rewrite `//./pipe/../UNC/server/...` to another machine.

### Key=value form

The usual key=value form of FiveM servers is still accepted, with its aliases (`server`, `ip`, `hostname`, `uid`, `user id`, `pwd`, `pass`, `db`, `dbname`, `initial catalog`, `socket`...). It always means MySQL or MariaDB:

```cfg
set mysql_connection_string "user=fivem;password=secret;host=127.0.0.1;port=3306;database=fivem"
```

In this form the password is taken as written, spaces included, as in existing FiveM strings, except for trailing spaces when the password is the last key: end the string with `;` to keep them. The other values lose their spaces.

### Options

Options go after `?` in a URL, or as extra keys in the key=value form.

| Option | Default | Purpose |
|---|---|---|
| `sslmode` (aliases `ssl-mode`, `ssl_mode`, `ssl`) | depends on the host | TLS policy, see [TLS](#tls) |
| `sslrootcert` | none | Certificate of the authority that signed the server's, as a path relative to the `orvexorm` resource, or `system` (the authorities Node trusts by default, see [The modes](#the-modes)) |
| `poolSize` (alias `connectionLimit`) | 10 | Open connections at most (1 to 100). Interactive transactions get `poolSize - 2` of them at most: below 3, `ORM.interactive` has no connection left and the driver logs a warning at startup |
| `connectTimeout` (ms) or `connect_timeout` (s) | 10,000 ms | Time to open a connection |
| `acquireTimeout` (ms) | 10,000 | Wait for a free pooled connection, then `POOL_TIMEOUT` |
| `maxWaiting` | 1,000 | Requests waiting for a connection, then `POOL_BUSY` |
| `maxRows` | 10,000 | Rows in a result, then `RESULT_TOO_LARGE` (1 to 10,000,000) |
| `maxResultBytes` | 128 MiB | Size of a result (1 MiB to 1 GiB). A single row is also limited to 64 MiB: beyond that, the connection is closed with `PROTOCOL_ERROR` |
| `timezone` | `local` | Time zone of dates without one: `local`, `utc` or an offset such as `+02:00`. With `utc` or an offset, the driver also sets the session time zone (`SET time_zone` on MySQL and MariaDB, `TimeZone` on PostgreSQL). MariaDB accepts an offset from `-12:59` to `+13:00`, MySQL from `-13:59` to `+14:00`; beyond that, opening fails with `CONFIG_INVALID`. Keep `local` with models, which read dates back in that time zone |
| `allowCleartextPassword` | `false` | Cleartext password, only over verified TLS |

The options of older MySQL connectors that have no effect here (`multipleStatements`, `charset`, `namedPlaceholders`, `supportBigNumbers`, `dateStrings`, `waitForConnections`...) are ignored with a warning at startup. `charset=utf8mb4`, which txAdmin recipes add, is accepted without a warning, since the driver always uses utf8mb4. An unknown option is ignored too, and its text is never copied into the log.

:::caution[Memory]
`maxResultBytes` applies to each result. In the worst case the driver holds `poolSize × maxResultBytes` in memory. On a machine short of memory, lower one of the two values.
:::

:::caution[Session time zone and server functions]
With `timezone=utc` or an offset, the session time zone also applies to `NOW()`, `CURRENT_TIMESTAMP`, `CURDATE()` and `DATETIME` columns with `DEFAULT CURRENT_TIMESTAMP`: on a MySQL or MariaDB server that is not on UTC, they give the UTC time (or the offset's), no longer the server's local time. `DATETIME` rows written before this setting stay in local time: one column can then hold two time zones. If you switch to `timezone=utc` on such a server, check these columns, or keep `local`.
:::

:::caution[Large results and hitches]
A result reaches Lua in one block, on the server's main thread. On FXServer, 50,000 narrow rows cost 290 ms and 34 MB more (spike S1 measurement): every player feels it. That is why `maxRows` defaults to 10,000. Paginate reads with `limit` and `offset` (or `paginate`) instead of reading everything at once. Above `orvex_large_result_rows` rows (10,000 by default) in one result or batch, the driver logs a warning naming the resource and the row count, never the SQL, at most once a minute per resource. Every large result is counted in `stats().largeResults`, even when the warning is not repeated. With the default, a single query only reaches it if you raise `maxRows`; set it lower (`set orvex_large_result_rows 1000`) to spot the resources that read too much before they hit `RESULT_TOO_LARGE`.
:::

## TLS

### The rule

| Host | Default encryption | Without TLS |
|---|---|---|
| `localhost`, `127.0.0.1`, `::1`, local socket | none | accepted |
| Any other host | TLS with full certificate verification (`verify-full`) | refused |

Everything else is a **remote** host: a LAN IP, `10.x`, `192.168.x`, a Docker service name, but also `localhost.` (with a trailing dot), `127.1` or `0.0.0.0`. The driver makes no DNS lookup to decide. For `localhost`, it checks after connecting that the address reached is a loopback address, before sending any credential.

Towards a remote host, there is never a fallback to clear text:

- when the server cannot encrypt, the connection fails with `TLS_UNAVAILABLE`;
- when the string asks for clear text (`sslmode=disable`, `allow` or `prefer`), it fails with `TLS_REQUIRED`;
- when the certificate does not verify, it fails with `TLS_CERT_INVALID`.

TLS 1.2 at least. On a local host, TLS stays possible when you ask for it with an `sslmode`, except on a local socket: a socket is never encrypted, so the driver ignores the `sslmode` and writes a warning to the log.

### The modes

| `sslmode` | Encrypted | Certificate verified | Host name verified |
|---|---|---|---|
| `verify-full` (remote default; aliases `verify-identity`, `ssl=true`) | Yes | Yes | Yes |
| `verify-ca` (with `sslrootcert`) | Yes | Yes | No |
| `require` (aliases `required`, `ssl={"rejectUnauthorized":false}`) | Yes | No | No |
| `disable`, `allow`, `prefer` | No | — | — |

As with libpq: `verify-ca` requires an `sslrootcert` file, and `sslrootcert=system` is only accepted with `verify-full`. `system` means the public authorities Node trusts by default (the Mozilla list bundled with Node, plus the `NODE_EXTRA_CA_CERTS` file), not the operating system's certificate store: an authority installed only in that store, such as a company authority, is refused, so point `sslrootcert` at its file. `require` with an `sslrootcert` file means `verify-ca`.

### Self-signed certificate: `verify-ca`

A database hosted on another machine often has a self-signed certificate. Copy the certificate of the authority that signed it into the `orvexorm` resource (for example `orvexorm/certs/ca.pem`) and point at it:

```cfg
set orvex_connection_string "mysql://fivem:pw@10.0.0.5/fivem?sslmode=verify-ca&sslrootcert=certs/ca.pem"
```

The path is relative to the `orvexorm` resource folder; an absolute path or one that holds `..` is refused.

`sslmode=require` encrypts without verifying: a server in the middle could read the traffic and downgrade the authentication (md5, or none at all on PostgreSQL). The driver writes a warning to the log. Prefer `verify-ca`.

:::caution[MySQL 8, `caching_sha2_password` and `require`]
The driver never sends the password over unverified TLS. Yet MySQL 8 asks for that password on the first connection of a `caching_sha2_password` user (the MySQL 8 default) after every server restart or `FLUSH PRIVILEGES`. With `sslmode=require` towards a remote host, the connection then fails with `AUTH_UNSUPPORTED` until another client fills that cache. This refusal depends on the server state: the pool retries with a doubling delay, 2 min at most, and recovers by itself once the cache is filled. The lasting fix: `sslmode=verify-ca` with `sslrootcert`.
:::

### Enabling TLS on the server

- **MySQL 8** generates a self-signed certificate and its authority (`ca.pem`, in the data directory) on first start. Copy that `ca.pem` into the resource and use `sslmode=verify-ca`.
- **MariaDB**: set `ssl_cert`, `ssl_key` and `ssl_ca` in the `[mariadb]` section of the configuration, then restart. Without a configured certificate, MariaDB 11.4 and later generates one at each start, which no `sslrootcert` can verify: only `require` accepts it.
- **PostgreSQL**: `ssl = on`, `ssl_cert_file` and `ssl_key_file` in `postgresql.conf`, and `hostssl` lines in `pg_hba.conf`.

### Docker and local network

A database in another container, on the local network or behind a private IP is remote: without TLS it is refused. Two ways out:

- enable TLS on the database, as above;
- when FXServer runs on the same machine as the container, publish the database port on the loopback (`127.0.0.1:3306:3306`) and connect to `127.0.0.1`.

## Authentication

| Database | Accepted methods |
|---|---|
| MySQL | `caching_sha2_password`, `mysql_native_password` |
| MariaDB | `mysql_native_password` |
| PostgreSQL | SCRAM-SHA-256, md5, `trust`; cleartext password only with `allowCleartextPassword=true` over verified TLS |

Any other method (`client_ed25519`, `sha256_password`, Kerberos, GSS, SSPI, SCRAM-PLUS...) gives `AUTH_UNSUPPORTED`, with the `ALTER USER` statement that fits your server. A refused password gives `AUTH_FAILED`.

Servers older than MySQL 8.0, MariaDB 10.4 or PostgreSQL 14 are refused at connection time with `CONNECT_FAILED`. MySQL and MariaDB are checked before any credential is sent; PostgreSQL only reports its version after login, so it is checked right after.

## Pool and startup

The pool belongs to the `orvexorm` resource and serves every resource that imports the ORM. It opens its connections one at a time, on demand, up to `poolSize`. A connection idle for 30 s is checked with a ping before it serves again; a connection unused for 10 min is closed.

- **Startup**: as long as the database has never answered, requests wait up to `orvex_boot_wait_ms` (60 s by default). The database may therefore start after `orvexorm`.
- **Outage**: after three connection failures in a row, the pool opens no connection until the next attempt, and a request with no connection available fails at once with `CONNECT_FAILED`. A refused password or a TLS problem spaces the attempts by 5 min and is logged only once. The one exception: the `caching_sha2_password` refusal described in [TLS](#tls), which keeps the short delay.
- **Recovery**: after a database restart, the running requests fail with `CONNECTION_LOST`, then the pool reopens its connections without restarting the resource. The driver never replays a request by itself.
- **Shutdown**: `stop orvexorm` closes every connection at once; the database rolls back the transactions that were not committed.

Wait for the database before your migrations with `OrvexORM.ready()`:

```lua
CreateThread(function()
    local info = OrvexORM.ready()   -- raises a typed error if the database stays unreachable
    print(("Database %s %s, TLS: %s"):format(info.flavor, info.serverVersion, tostring(info.tls)))
    OrvexORM.migrate()
end)
```

If another database resource stays started for a framework (ESX, QBCore, Qbox), the two pools live side by side: check that the database's `max_connections` covers both.

### Sizing the pool

One FXServer opens at most `poolSize` connections, plus one side connection on MySQL and MariaDB, used for `KILL QUERY` and opened only after a query has timed out. On PostgreSQL, a cancel request does not hold a backend slot.

To size the database, add up:

- `poolSize + 1` for every FXServer (or instance) that runs OrvexORM;
- every other pool on the same database: another database resource kept for a framework, Studio, admin tools;
- some headroom: MySQL keeps one extra slot for `SUPER` users, and PostgreSQL reserves `superuser_reserved_connections` (3 by default).

The total must stay below the database's `max_connections`. Raise `poolSize` only when `orvexorm status` shows `waiting` above 0 for a sustained period, or when `POOL_TIMEOUT` errors appear, not before.

When calls find no free connection (`POOL_TIMEOUT`, `POOL_BUSY`), the console says so at most once a minute, with the number of refused calls since the last line and the current `poolSize`. Look for slow queries or long transactions first: a bigger pool only hides them.

## The convars

| Convar | Default | Purpose |
|---|---|---|
| `orvex_connection_string` | — (falls back to `mysql_connection_string`) | Connection string |
| `orvex_query_timeout` | 60,000 | Longest a query may run, in ms. `0` disables it (not recommended) |
| `orvex_transaction_timeout` | 30,000 | Longest an [interactive transaction](/docs/guides/transactions#interactive-transactions) may run, in ms (1,000 to 300,000) |
| `orvex_transaction_isolation_level` | `READ COMMITTED` (falls back to `mysql_transaction_isolation_level`) | Isolation level: a name, or `1` to `4` |
| `orvex_boot_wait_ms` | 60,000 | Wait for the first connection at startup, in ms (0 to 600,000) |
| `orvex_slow_query_ms` | 0 (disabled) | Threshold of the slow query log, in ms |
| `orvex_large_result_rows` | 10,000 | Rows in one result or batch above which the driver warns (0 to 10,000,000). `0` turns the warning and `stats().largeResults` off |
| `orvex_debug` | empty (each resource follows its `ORM.debug()`) | Debug mode from the server: `true` (or `1`) in every resource, `false` (or `0`) nowhere, or a comma-separated list of resources. Set, it wins over [`ORM.debug()`](/docs/api/orm#ormdebugenabled) |
| `orvex_error_events` | `true` | `false` (or `0`) stops the [`orvexorm:error` event](/docs/guides/errors#error-event) |
| `orvex_studio_token`, `orvex_studio_allow`, `orvex_studio_host` | — | [Studio](/docs/guides/studio) settings |

The driver reads its convars when the `orvexorm` resource starts: after a change, run `restart orvexorm`. Only `orvex_slow_query_ms`, `orvex_debug` and `orvex_error_events`, read by the ORM, apply within a second.

In FxDK, the **Project Settings** page lists the main convars under **OrvexORM**: the connection string (masked, never pre-filled), `orvex_query_timeout`, `orvex_transaction_timeout`, `orvex_boot_wait_ms`, `orvex_slow_query_ms`, `orvex_large_result_rows` and `orvex_error_events`, with their defaults and limits. They stay plain `set` convars: none is sent to players or published in the server list. On a server without FxDK, nothing changes: you set them in `server.cfg` as before.

`orvex_debug` names resources exactly as `GetCurrentResourceName()` returns them, case included. Debug lines hold the SQL and the number of parameters, never their values.

`orvex_transaction_isolation_level` is strict: an unknown value prevents startup (`CONFIG_INVALID`). `mysql_transaction_isolation_level` stays lenient: a value outside 1 to 4 falls back to `READ COMMITTED` with a warning.

These `mysql_*` convars have no effect on OrvexORM: `mysql_slow_query_warning`, `mysql_debug`, `mysql_ui`, `mysql_log_size`.

## Timeouts and cancellation

When `orvex_query_timeout` runs out, the call raises `QUERY_TIMEOUT` (`query timed out after N ms: <start of the query>`) and the driver cancels the query on the server (`KILL QUERY` on MySQL and MariaDB, `CancelRequest` on PostgreSQL). A write that timed out may have been applied despite the error: check before trying again.

A call can only **shorten** this timeout, never extend it: `tx:query(sql, params, { timeoutMs = 2000 })`.

## Slow query log

```cfg
set orvex_slow_query_ms 200
```

Any query that lasts at least 200 ms is logged as a warning, with the first 80 characters of the SQL (spaces collapsed), its duration and the threshold, never its parameters. Models, raw SQL, transactions and interactive transactions are covered. A failed query is logged too.

The line also names the resource that sent the query (`resource`) and, when the driver can tell, splits `durationMs` in three:

```json
{"bridgeMs":20.5,"dbMs":41.5,"durationMs":312,"level":"warn","message":"[OrvexORM] slow query","poolWaitMs":250,"resource":"my_shop","service":"orvexorm","sql":"SELECT * FROM `shops` WHERE `id` = ?","thresholdMs":200,"timestamp":"2026-12-18T20:14:03Z"}
```

- `dbMs`: time spent on the connection, measured by the driver. It is not pure database time: a busy driver inflates it too.
- `poolWaitMs`: time spent waiting for a free connection. A high value means the pool is full: see [Monitoring the driver](#monitoring-the-driver).
- `bridgeMs`: the rest, between the resource and the driver (exports, server ticks). A high value points at a server that freezes, not at the database.

The threshold applies to `durationMs`, the full time the resource waited, so a frozen server shows up too. For a transaction, `dbMs` adds up its queries. Interactive transactions, and custom drivers that do not report these times, give `resource` and `durationMs` only.

Values passed as parameters never show up. A literal written straight into raw SQL, however, shows up in the excerpt, except the passwords of the `IDENTIFIED BY '…'`, `PASSWORD('…')` and `PASSWORD '…'` forms, which are masked.

## Monitoring the driver

The `orvexorm` resource exposes two read exports. Like all its exports, they answer with an envelope `{ ok = true, value = ... }` or `{ ok = false, error = ... }`:

```lua
local info = exports.orvexorm:info().value
-- version, dialect ("mysql" or "postgres"), flavor ("mysql", "mariadb", "postgres"),
-- serverVersion, ready, tls, limits, game ("gta5" or "rdr3"); never the host or the credentials

local stats = exports.orvexorm:stats().value
```

From a resource that imports the ORM, [`OrvexORM.stats()`](/docs/api/orm#ormstats) returns the same table without the envelope, and [`OrvexORM.ping()`](/docs/api/orm#ormping) times a round trip to the database (in a thread).

`stats()` gives:

- `pool`: `size`, `open`, `idle`, `busy`, `waiting`, circuit breaker state (`breaker`, `consecutiveFailures`);
- `sessions`: open interactive transactions (`open`, `pinned`, `waiting`, `byResource`);
- `counters`, `errors` (error count per code), `resources` (calls per resource);
- `largeResults`: number of results (or batches) above `orvex_large_result_rows` rows (10,000 by default), per resource; the total is in `counters.largeResults`;
- `latency`: for `queries` (interactive transactions included), `batches`, `pings` and `sessions` (opening an interactive transaction), pool wait included:
  - `count`, `totalMs` and `maxMs` (the slowest call) since startup;
  - `peakMs`: the slowest call since startup or the last `orvexorm reset`;
  - `recent`: over the last minute (`windowMs`, at most the latest 4,096 calls), `count`, `p50Ms`, `p95Ms`, `p99Ms` and `maxMs`.

  `commit` and `rollback` are not measured;
- `resourceLatency`: the database time of each resource since startup, its last stop or the last `orvexorm reset`, counting its queries, batches and the opening of its interactive transactions, pool wait included: `count`, `totalMs`, `maxMs` and `recentP95Ms` (p95 of its calls of the last minute, at most its latest 256). A resource that stops loses this entry, not its count in `resources`; its calls still running at the stop are not timed, even once it has restarted. At most 256 resources are timed at once; the calls of the others still show in `resources`;
- `statements`: hits and misses of the prepared statement cache, on MySQL and MariaDB; `nil` on PostgreSQL;
- `bridge.droppedAnswers`: answers not sent to a resource that stopped in the meantime.

Neither SQL nor parameters appear in it.

### The `orvexorm` console command

From the server console (txAdmin included), `orvexorm status` prints `info()` and `stats()` in a few lines: version, database, game (`gta5` or `rdr3`), pool state, counters, errors per code, large results per resource, the percentiles of the last minute and the 10 resources that spent the most time on the database (calls, total, max, p95 of the last minute). Nothing about the host, the user, the password or the database, no SQL and no parameter. `orvexorm reset` clears the `peakMs` values, the recent window and the time by resource, to measure after a spike. The command is restricted, and a player who types it gets nothing. Another server resource can still run it through `ExecuteCommand`, which the driver cannot tell apart from the console: the line `orvexorm reset` writes therefore names the resource that ran it (or says it came from the console), so an unexpected reset shows in the log.

`orvexorm debug` prints the current value of `orvex_debug`. `orvexorm debug add <resource>` turns debug mode on for one more resource, `orvexorm debug remove <resource>` takes it out of the list, and `orvexorm debug clear` empties the convar so that each resource follows its `ORM.debug()` again; removing the last listed resource does the same. When the convar is `true`, `add` and `remove` change nothing: run `clear` first. Like `reset`, every change prints a line naming the resource that made it, or the console.

## Operations and incidents

During an incident, type `orvexorm status` in the console first, then follow the line that matches the symptom.

### Every request fails

- `ready false` and an open `breaker`, with `errors` in `CONNECT_FAILED` or `CONNECT_TIMEOUT`: the database is unreachable. Check that it runs and that the firewall lets the traffic through. The pool recovers by itself when it comes back.
- `CONFIG_INVALID` naming the `timezone` option: the server refuses that offset (range in the message). Pick an accepted offset or `local`, then `restart orvexorm`.
- `AUTH_FAILED` or `TLS_*`: the password or TLS needs fixing. The pool waits 5 min between two attempts: after the fix, `restart orvexorm` saves the wait.
- `AUTH_UNSUPPORTED` right after a MySQL restart, with `sslmode=require`: see [TLS](#tls). Recovery is automatic within 2 min after another client's next connection. Each refused attempt drops the connection in the middle of authentication, and a MySQL server with its host cache on may count it toward `max_connect_errors` (100 by default): if the cache stays empty for hours, the FXServer host ends up blocked, even after recovery, until a `FLUSH HOSTS` (or `TRUNCATE performance_schema.host_cache`). The real fix remains `sslmode=verify-ca` or `verify-full`.

### Requests wait

- High `waiting` in `pool`, with `POOL_TIMEOUT` or `POOL_BUSY`: every connection is taken. Look for the resource that holds the most in `calls by resource` and in `sessions` (`byResource`), then for its slow queries in the [log](#slow-query-log).
- `p95Ms` or `p99Ms` of `queries` rising without pool wait: the database itself slows down (locks, missing index).
- To find the resource behind it: the top of `database time by resource` spends the most time on the database. A high total with a low p95 means many short calls (a loop, a missing cache); a high p95 means slow queries, to look up in the [log](#slow-query-log).

### The server hitches

- `largeResults` rising for a resource: it reads too many rows at once. Paginate its reads (see "Large results and hitches" above).
- Lua memory growing with the cache on: `OrvexORM.cacheStats()` gives `bytes` and `maxBytes` (see the [cache guide](./cache.md)).

After the fix, `orvexorm reset` then a new `orvexorm status` a few minutes later show whether the percentiles are back to normal.

### Profiling the ORM

To see how much of a frame the ORM itself takes, record a profile with the FXServer profiler: `profiler record 500` in the server console, then `profiler view`, which prints a link to open in Chrome (see the [FiveM documentation on the profiler](https://docs.fivem.net/docs/scripting-manual/debugging/using-profiler/)). While a recording runs, the Lua work of OrvexORM shows in the resource that imported it under three scopes:

| Scope | What it covers |
|---|---|
| `orvexorm:sql` | Building the SQL: query builder and model statements |
| `orvexorm:hydrate` | Turning rows into instances: decoding `json` and date columns, copying cached rows |
| `orvexorm:cache` | Cache keys, storing a result, invalidating a table |

The time spent waiting for the database is not in these scopes: no scope stays open across a database call, and none wraps your hooks. For the database side, use the [slow query log](#slow-query-log) and `orvexorm status`.

Nothing to turn on. The ORM checks whether the profiler records at most once per second, so the scopes show up within a second after `profiler record`. When nothing records, the cost is a clock read per wrapped call.

## Server shutdown with txAdmin

When txAdmin stops or restarts the server, it warns the resources first, then kills the process. What a resource has not written by then is lost. Nothing is guaranteed past that point: txAdmin itself says not to rely on these events when consistency is critical, so a save that matters is also written as the game goes, not only at the end.

### Save on the restart warnings

Before a scheduled restart, txAdmin raises `txAdmin:events:scheduledRestart` several times, with `secondsRemaining`. That is the right moment to save: there is time left, and a failure can still be retried. Like every local event, any resource can raise it, so check that it comes from `monitor`:

```lua
AddEventHandler("txAdmin:events:scheduledRestart", function(event)
    if GetInvokingResource() ~= "monitor" then return end
    if event.secondsRemaining <= 60 then
        CreateThread(savePlayers)
    end
end)
```

### At the shutdown announcement

Right before it kills the process, txAdmin raises `txAdmin:events:serverShuttingDown` with `delay`, the milliseconds left. [`OrvexORM.onShutdown(fn, opts?)`](/docs/api/orm#ormonshutdownfn-opts) runs `fn` in a thread at that moment, with a budget below the delay, and logs a callback still running after it. It is a last chance, not a plan: keep that save short.

At the same announcement, the `orvexorm` resource prints one line with the work still in flight, for instance:

```text
[OrvexORM] txAdmin announced the server shutdown in 5000 ms (connections in use: 3, waiting for a connection: 0, interactive transactions open: 1)
```

The driver refuses nothing and closes nothing at that point: other resources save on this very event, and the order in which resources receive it is not guaranteed. The connections close when `orvexorm` itself stops.

## Trust boundary

Any server resource can call the `orvexorm` exports (`query`, `batch`, `begin`...) and therefore read or write the database, as with any FiveM database connector. Only install resources you trust. Between resources, the driver isolates the interactive transactions (a resource cannot touch another one's session) and the session quotas.

## Common setups

### XAMPP or local MariaDB

```cfg
set orvex_connection_string "mysql://root@localhost/fivem"
```

XAMPP ships MariaDB 10.4 or later, accepted as is. On a local host, no TLS by default.

### Remote database at a host

```cfg
set orvex_connection_string "mysql://fivem:pw@db.host.example/fivem"
```

If the host presents a certificate signed by a public authority, `verify-full` (the default) is enough. Otherwise, ask for the certificate of its authority and switch to `verify-ca`.

### PostgreSQL

```cfg
set orvex_connection_string "postgres://fivem:pw@127.0.0.1:5432/fivem"
```

The differences between the databases are described in [Databases](/docs/guides/databases).
