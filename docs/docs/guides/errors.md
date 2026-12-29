---
sidebar_position: 3
title: "Database error codes — FiveM Lua ORM"
sidebar_label: "Error codes"
description: "The typed errors of OrvexORM 2.0: shape, fields, how to catch them in Lua with pcall, and the list of stable codes (connection, TLS, pool, queries, transactions, constraints)."
---

# Error codes

Since 2.0, a failing query **raises an error** instead of returning `nil`. That error carries a **stable code**, the same on MySQL, MariaDB and PostgreSQL. Always compare the code, never the text of the message.

## Shape of an error

The raised error is a Lua table (`OrvexDbError`):

| Field | Content |
|---|---|
| `code` | Stable code: `UNIQUE_VIOLATION`, `QUERY_TIMEOUT`, `TLS_REQUIRED`... |
| `message` | English message. It never holds a bound param, but a `QUERY_TIMEOUT` message quotes the first 80 characters of the SQL: a literal written inline in raw SQL can show up there |
| `retryable` | `true` when trying again later may succeed (informative: the ORM never retries by itself, except `OrvexORM.interactive` with [`opts.retries`](/docs/guides/transactions#options)) |
| `sqlState` | SQLSTATE code of the database, when there is one |
| `dbCode` | MySQL or MariaDB error number |
| `constraint` | Name of the constraint at fault, when the database gives it |
| `index` | In a batch, number of the failing query (from 1). For a `PARAMS_INVALID` outside a batch, position of the faulty parameter (from 1) |
| `dbMessage` | Raw text returned by the database |

`tostring(err)` gives `[OrvexORM] CODE: message`, so a `print(err)` or an uncaught error stay readable.

:::danger[`dbMessage` may hold data]
The database text may copy the values of a row ("Duplicate entry 'license:abc'"). Never send it to a player. The ORM log strips it from everything it writes, and the Studio never returns it to the browser.

Do not send `err.message` or `tostring(err)` to a client either (with `TriggerClientEvent`, for example): send only `err.code`.

The same goes for the error raised by `createMany` or `createWith` and for the one `ORM.transaction` returns as its fourth value: they carry the `dbMessage` of the failing statement. In a log, write `tostring(err)` or `err.code`, never the whole table (`json.encode(err)`). The `createWith` message also names the keys of the created rows (`table#key`): it is meant for the server logs, not for players.
:::

## Catching an error

```lua
local ok, err = pcall(User.create, { identifier = license, money = 500 })
if not ok then
    if OrvexDriver.errorCode(err) == "UNIQUE_VIOLATION" then
        print("This player already exists")
    else
        error(err, 0)  -- raises the error again, unchanged
    end
end
```

`OrvexDriver.errorCode(err)` returns the code of a driver error, and `nil` for any other Lua error (a typo in your code, a model validation). `err.code` works too when you know the error comes from the driver.

Transactions do not always raise:

- `OrvexORM.transaction` returns `false, false, "query N failed: CODE: message"` when a query of the batch fails, and raises the other errors (unreachable database, `COMMIT_UNKNOWN`);
- `OrvexORM.interactive` returns `false` and the error when nothing was written, and only raises `COMMIT_UNKNOWN`. See [Transactions](/docs/guides/transactions#what-orvexorminteractivefn-opts-returns).

## Configuration and connection

| Code | Cause | What to do |
|---|---|---|
| `CONFIG_MISSING` | Neither `orvex_connection_string` nor `mysql_connection_string` | Add the convar with `set` |
| `CONFIG_INVALID` | Malformed string or convar (the message gives the position and the key) | Fix the value, then `restart orvexorm` |
| `CONNECT_FAILED` | Database unreachable, or circuit breaker open after several failures | Check the host, the port and that the database runs; the message names the system error (`ECONNREFUSED`...) with a hint, see [Troubleshooting](./troubleshooting.md) |
| `CONNECT_TIMEOUT` | No answer within `connectTimeout`, or `OrvexORM.ready()` timed out | Check the firewall and the address |
| `TLS_REQUIRED` | Remote host with an `sslmode` that accepts clear text | Enable TLS, see [Connection](/docs/guides/connection#tls) |
| `TLS_UNAVAILABLE` | Remote host, but the server cannot encrypt | Enable TLS on the server |
| `TLS_CERT_INVALID` | Certificate not verified (unknown authority, other name) | `sslmode=verify-ca` with `sslrootcert` for a self-signed certificate |
| `AUTH_FAILED` | User or password refused | Check the credentials (next attempt in 5 min) |
| `AUTH_UNSUPPORTED` | Authentication method not handled, or `caching_sha2_password` password asked over unverified TLS (the only retryable case) | Apply the `ALTER USER` given in the message; in the second case, switch to `sslmode=verify-ca` |
| `RUNTIME_UNSUPPORTED` | The driver runs on a Node older than 22 | Update FXServer (12913 or later) |

## Pool and timeouts

| Code | Cause | What to do |
|---|---|---|
| `POOL_TIMEOUT` | No free connection within `acquireTimeout`, or interactive transaction quota reached | Shorten long queries, raise `poolSize` |
| `POOL_BUSY` | More than `maxWaiting` requests waiting | The server is overloaded: reduce the load |
| `POOL_CLOSED` | The `orvexorm` resource is stopping | — |
| `CONNECTION_LOST` | Connection cut during the query | The query may have been applied: check before trying again |
| `QUERY_TIMEOUT` | Query longer than `orvex_query_timeout`; it is cancelled on the server | A write may have been applied: check before trying again |
| `RESULT_TOO_LARGE` | Result beyond `maxRows` or `maxResultBytes` (a single row over 64 MiB gives `PROTOCOL_ERROR` instead) | Paginate (`paginate`, `chunkById`) |

## Queries

| Code | Cause |
|---|---|
| `PARAMS_INVALID` | Wrong parameters: number of `?` different from the number of values, nested table, `NaN`, more than 65,535 parameters, `?` and `$n` mixed |
| `STATEMENT_UNSUPPORTED` | Transaction control or lock statement (`BEGIN`, `COMMIT`, `SAVEPOINT`, `LOCK TABLES`...), refused for a single query, in a batch and in an interactive transaction; a statement that cannot be prepared; or a procedure that leaves its transaction open (`START TRANSACTION` without `COMMIT`), whose writes are rolled back |
| `PROTOCOL_ERROR` | Unreadable answer from the server, or a single message over 64 MiB (a row of a result, for example); the connection is closed |
| `SYNTAX_ERROR` | SQL syntax error |
| `UNDEFINED_TABLE` | Unknown table |
| `UNDEFINED_COLUMN` | Unknown column |
| `DUPLICATE_OBJECT` | Table, index or constraint that already exists |
| `PERMISSION_DENIED` | The SQL user lacks the rights; or a resource other than `orvexorm` called the `queryLog` export, which only the Studio uses ([Query log](/docs/guides/studio#query-log)) |
| `DB_ERROR` | Other database error, with no more precise code |
| `INTERNAL_ERROR` | Unexpected error inside the driver itself (a bug: report it) |

## Data and constraints

| Code | Cause |
|---|---|
| `UNIQUE_VIOLATION` | Duplicate value on a primary or unique key |
| `FOREIGN_KEY_VIOLATION` | Foreign key without a matching row, or row still referenced |
| `NOT_NULL_VIOLATION` | `NULL` in a `NOT NULL` column |
| `CHECK_VIOLATION` | `CHECK` constraint not met (a value outside an `enum` on PostgreSQL, for example) |
| `DATA_TOO_LONG` | Text too long for the column |
| `OUT_OF_RANGE` | Number outside the column bounds, or another value the server classes under SQLSTATE `22003` (an unreadable geometry, error 1416 on MySQL and MariaDB) |
| `INVALID_VALUE` | Value the column refuses (malformed date or number) |

## Concurrency and transactions

| Code | Cause | What to do |
|---|---|---|
| `DEADLOCK` | Deadlock detected by the database; the transaction is rolled back | Run the whole transaction again (`retries` of `OrvexORM.interactive` does it for you) |
| `SERIALIZATION_FAILURE` | Conflict under `SERIALIZABLE` or `REPEATABLE READ` isolation | Run the whole transaction again (`retries` of `OrvexORM.interactive` does it for you) |
| `LOCK_TIMEOUT` | A lock was awaited too long | Shorten the transactions that hold that lock |
| `TX_ABORTED` | Statement sent after an error in an interactive transaction, or `COMMIT` after a `createMany` that stopped part-way | Let the transaction roll back |
| `COMMIT_UNKNOWN` | No answer from the server to the `COMMIT` (connection lost, timeout, driver that no longer answers), or a statement that committed the transaction by itself in a batch or an interactive transaction (DDL on MySQL and MariaDB, even one that fails or waits too long for a lock): nobody knows what is written | Check in the database before trying again |
| `SESSION_EXPIRED` | Interactive transaction longer than `orvex_transaction_timeout`; it was rolled back | Shorten the function |
| `SESSION_BUSY` | Two statements at once on the same interactive transaction | One statement at a time |
| `SESSION_FOREIGN` | A resource uses another one's transaction | — |
| `SESSION_NOT_FOUND` | Unknown interactive transaction | — |

## Lua side only

| Code | Cause | What to do |
|---|---|---|
| `THREAD_REQUIRED` | Database call outside a thread, raised before the call reaches the driver: nothing is sent to the database | Call from `CreateThread`, an event or command handler |
| `DRIVER_NOT_LOADED` | The `orvexorm` exports are missing | Start `orvexorm` before your resource; check FXServer 12913 or later and Node 22 in the console |
| `DRIVER_UNRESPONSIVE` | The driver did not answer in time, or `orvexorm` stopped during the call | Look at the `orvexorm` console; a write may have been applied |

Errors of the ORM itself (model validation, empty `where`, unknown field) are strings starting with `[OrvexORM]`, without a code. The Studio has its own HTTP codes, described in [Studio](/docs/guides/studio).

## Error event

Each statement that fails with a typed error also raises the local server event `orvexorm:error`, in the resource that sent it. A logging resource can then collect every database error of the server (Discord, Loki, a file) without touching the other resources.

```lua
AddEventHandler("orvexorm:error", function(event)
    if event.resource ~= GetInvokingResource() then return end -- raised by another resource
    print(("[db] %s in %s after %s ms (retryable: %s)")
        :format(event.code, event.resource, event.durationMs, tostring(event.retryable)))
end)
```

| Field | Content |
|---|---|
| `code` | Stable code of the error (`UNIQUE_VIOLATION`, `QUERY_TIMEOUT`...) |
| `resource` | Resource that sent the statement |
| `durationMs` | Time of the call, in ms, as the calling resource saw it |
| `retryable` | Same as on the error |

The event carries nothing else: no SQL, no parameter, no message and no `dbMessage`, because every server resource can listen to it.

- Models, raw SQL, `ORM.transaction` batches (which return `false` instead of raising) and the statements, `BEGIN` and `COMMIT` of `ORM.interactive` are covered. An error caught with `pcall` is reported too: the ORM cannot tell an expected error from another.
- Errors without a code (ORM validation, a custom driver that raises a string) raise no event.
- A handler that fails does not change the error the caller receives.
- Any server resource can raise `orvexorm:error` with `TriggerEvent`. The real event comes from the resource named in `resource`: check it against `GetInvokingResource()`, as above.
- Do not write to the database from the handler. When the database is down, each failed write would raise a new event, in a loop.

`set orvex_error_events false` stops the event; the ORM reads the convar at most once a second. See [the convars](/docs/guides/connection#the-convars).
