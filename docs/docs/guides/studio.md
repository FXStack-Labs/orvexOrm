---
sidebar_position: 11
title: "Studio — Web Database Interface for FiveM"
sidebar_label: "OrvexORM Studio"
description: "Launch OrvexORM Studio on your FiveM server to browse and edit your MySQL, MariaDB or PostgreSQL database in the browser: token, SSH tunnel, address allowlist and protections."
---

# OrvexORM Studio

OrvexORM Studio is a **web interface** that lets you visualize and manage your database directly from your browser. It's like Prisma Studio, but for FiveM.

## Launch

No installation required. The studio is 100% Lua, built directly into the orvexorm resource. It works on **MySQL**, **MariaDB** and **PostgreSQL**: its queries go through the ORM's default adapter and its dialect, like the models' queries.

### From the txAdmin console

Simply type in the console:

```
orvexstudio
```

The studio:
1. Generates a **secret token** from the system's secure random source, or uses the `orvex_studio_token` convar if it is set (it must be strong enough, otherwise the Studio refuses to start: see [Fixed token](#fixed-token-orvex_studio_token))
2. Enables the web routes built into the resource
3. Prints the access URL in the console

```
══════════════════════════════════════════════════
  OrvexORM Studio
══════════════════════════════════════════════════

  URL : http://localhost:30120/orvexorm/?token=a1b2c3d4e5f6...
  This URL holds the token: console output may be mirrored to txAdmin and log files, stop the Studio when done.

  Allowed addresses : 127.0.0.1, ::1 (convar orvex_studio_allow)

  The allowlist and the lockout use the TCP peer address (req.address).
  Behind a reverse proxy on the same host every client looks like 127.0.0.1:
  the loopback default then admits everyone the proxy serves.

  Share this URL only with trusted people.
  Traffic is plain HTTP: from a remote machine, use an SSH tunnel
  (ssh -L 30120:127.0.0.1:30120 user@server) instead of widening the allowlist.
  Stop the Studio as soon as you are done.
  Type 'orvexstudio stop' to stop.
  This Studio session expires after 30 minutes.

══════════════════════════════════════════════════
```

The URL holds the token: the console may be mirrored to txAdmin or to log files, hence the warning right below it. Stop the Studio as soon as you are done, and do not paste the full console into a ticket or a public channel while it runs.

To stop it:
```
orvexstudio stop
```

### Remote access: SSH tunnel (recommended)

By default, the Studio **only answers local connections** (`127.0.0.1` and `::1`). If your server is remote, do not open the Studio to the network: create an SSH tunnel from your computer, which makes your connection look local.

```bash
# On your computer
ssh -L 30120:127.0.0.1:30120 user@your-server
```

Keep that terminal open, then open the URL printed in the console, as is, in your browser:

```
http://localhost:30120/orvexorm/?token=a1b2c3d4...
```

Port `30120` is FiveM's default HTTP port (the same as your server). On a server that listens on another port (`netPort`, set by the first `endpoint_add_tcp`), the banner prints that port in the URL and in the tunnel command: use it on both sides (`-L <port>:127.0.0.1:<port>`).

### Allowing other addresses: `orvex_studio_allow`

The `orvex_studio_allow` convar lists the allowed addresses. It is read **when `orvexstudio` starts**: change it before starting the Studio (or run `orvexstudio stop` then `orvexstudio`).

```cfg title="server.cfg (or console)"
# Default: loopback only
set orvex_studio_allow "127.0.0.1, ::1"

# Add a LAN machine and an IPv4 range
set orvex_studio_allow "127.0.0.1, ::1, 192.168.1.20, 10.0.0.0/24"

# Any address (not recommended)
set orvex_studio_allow "*"
```

| Entry | Example | Effect |
|---|---|---|
| Exact IPv4 or IPv6 address | `192.168.1.20`, `::1` | Allows that address |
| IPv4 CIDR range | `10.0.0.0/24` | Allows the whole range |
| `*` | `*` | Allows every address |

Entries are separated by commas or spaces. An invalid entry is ignored (a message is printed in the console); if no entry is valid, **nobody** is allowed. An empty value falls back to the default.

:::danger[Traffic is plain HTTP]
The Studio has no HTTPS: when you widen the list, the token and your database contents travel **in cleartext** over the network. Always prefer the SSH tunnel.
:::

:::caution[Behind a proxy (txAdmin, reverse proxy)]
The allowlist, the request limit and the brute-force lockout use the **TCP peer address** (`req.address`), not a header such as `X-Forwarded-For`. Behind a proxy, that is **the proxy's** address, for every client. With a reverse proxy on the **same host**, everyone therefore arrives as `127.0.0.1`: the default (loopback) allowlist admits **every** client the proxy serves, and a single lockout blocks everyone. Never expose the Studio's `/orvexorm/` path through a public proxy, and never allow the address of a proxy exposed to the internet.
:::

### Access through a host name: `orvex_studio_host`

The Studio also checks the `Host` header of every request. It accepts `localhost`, an IP address (`127.0.0.1`, `192.168.1.20`, `[::1]`) with any port, and the names listed in the `orvex_studio_host` convar. Any other name gets a plain `404 Not Found`, with no log and no counting: a web page that points its own domain name at your server (DNS rebinding) cannot talk to the Studio. If you open the Studio through a name (an `/etc/hosts` entry, a local network name), add it:

```cfg title="server.cfg"
set orvex_studio_host "myserver.lan, dev.local"
```

Names are separated by commas or spaces, without a port. Like `orvex_studio_allow`, the convar is read when `orvexstudio` starts.

## Security

The studio is protected by a **random token** generated on every launch from `/dev/urandom`. If that source is unavailable (**Windows** server), the Studio does not generate a predictable token: it refuses to start until `orvex_studio_token` is set.

### Fixed token: `orvex_studio_token`

You can provide your own token, which is required on Windows:

```bash
openssl rand -hex 32
```

```cfg title="server.cfg"
set orvex_studio_token "paste-the-64-generated-characters-here"
```

The token is **checked** on launch: it needs at least 32 characters, at least 10 distinct characters and about 128 bits of entropy (length x log2 of the number of distinct characters). A token that is too short or too repetitive (`aaaa...`, `12341234...`, a repeated pattern such as `0123456789` four times, a password) makes the Studio refuse to start, with this console message:

```
orvex_studio_token is too weak: use at least 32 random characters (128 bits or more). Generate one with: openssl rand -hex 32
```

`openssl rand -hex 32` (64 hex characters) and `openssl rand -base64 32` pass comfortably. This check is a heuristic: it rules out obviously weak tokens, it does not measure the real entropy of a hand-picked token. If your current token is refused after an update, generate a new one with `openssl rand -hex 32`.

:::info[Host without `/dev/urandom` (Windows)]
The page's CSP nonce, which only guards against script injection, is then filled from the bundled driver's secure RNG (`node:crypto`), which is strong on Windows too. Only if that driver randomness is unreachable does the nonce fall back to `math.random` (seeded from the clock and the token), and the console then prints a warning. The token itself never falls back to that source: it comes from `orvex_studio_token`.
:::

### Protections

- **Network filtering**: a request from an address outside `orvex_studio_allow`, whose `Host` header is not accepted (see [`orvex_studio_host`](#access-through-a-host-name-orvex_studio_host)) or that the browser marks `Sec-Fetch-Site: cross-site` gets a plain `404 Not Found`, with no log, before any counting
- Stopped Studio: every request gets the same `404 Not Found` (no log, nothing reveals that it exists)
- The token in the URL (`?token=`) is accepted **only for the first page load**. The page removes it from the address bar, keeps it in memory and then sends it in the `X-Studio-Token` header. The `/api/*` routes refuse the token as a URL parameter (`403`)
- Reloading the page after the token was removed gives a `403`: reopen the URL printed in the console
- No authentication cookie is created
- The token expires after **30 minutes**; run `orvexstudio` again to start a new session (new token, new URL), without going through `orvexstudio stop`. The lockouts and counters of the old session are cleared. As long as the session has not expired, `orvexstudio` answers "Already running"
- Without a valid token, the request returns `403`
- **Brute-force protection**: an IP is locked out for **5 minutes** after **5 invalid tokens** sent in the `X-Studio-Token` header. During the lockout, every request from that address gets a `429`, the valid token included: a right guess cannot be told from a wrong one. A wrong token in the URL (`/?token=...`) gets a `403` and does not count towards the lockout: a third-party web page therefore cannot lock your address (or the SSH tunnel's entry) by firing links at it. Beyond **20 wrong URL tokens per minute**, every token passed as a URL parameter, even the valid one, gets a `429` until the minute ends; the token sent in the header is not affected. Every `429` (lockout, request limit, URL token limit) carries a `Retry-After` header with the seconds left in the lockout or the window
- Other resources on the server are not filtered: they already have database access, and a request sent with `PerformHttpRequest` comes from the local address. A malicious resource can therefore lock out the loopback. Restarting `orvexstudio` (after `orvexstudio stop`) clears the lockouts; only install resources you trust
- Requests without a valid token are limited to **120 per minute per address**: a page that floods requests does not block the ones carrying the right token. Request bodies are limited to **1 MiB** and are only read after the token is verified. A request the Studio cannot read keeps the `VALIDATION_ERROR` code, with a precise status and `reason`: a body over 1 MiB gets `413` (`BODY_TOO_LARGE`), malformed JSON `400` (`MALFORMED_JSON`), a request path over 2048 characters `414` (`URI_TOO_LONG`). Invalid fields still get `422`
- The page only answers `GET` and `HEAD`. Another method, or a method a `/api/*` route does not expect, gets a `405` with an `Allow` header
- A write (insert, update, delete) accepts only **string, number, boolean or `null`** values for the columns and the primary key: a JSON object or array gets a `422`
- **Primary key checked by the server**: an edit or a deletion must name exactly the table's primary key, read from `information_schema`. A partial key (one column of a composite key), a column outside the key, a table without a primary key or a binary primary key gets a `422`. The columns written, filtered or sorted must exist in the table, and every table route (the count included) only serves the base tables the introspection lists: a view or a catalog relation (`pg_stat_activity`...) gets a `404`. On PostgreSQL the table name is qualified by the schema it was read in (`"public"."users"`), so that `search_path` cannot resolve it to `pg_catalog` or a temporary table
- **One row at most per write**: `LIMIT 1` on MySQL and MariaDB; on PostgreSQL, which has no `LIMIT` in `UPDATE` and `DELETE`, the write runs in an [interactive transaction](/docs/guides/transactions) rolled back when it touches more than one row (`409`). That transaction holds a connection of the pool, the game server's pool: the Studio opens **one at a time** (a second simultaneous write gets `503` with `reason = STUDIO_WRITE_BUSY`), the statement waits at most 5 seconds for a lock (`504`) and the transaction lasts at most 10 seconds. The pool needs at least 3 connections (`poolSize`), otherwise the write gets `503` (`reason = POOL_BUSY`)
- **Database errors**: the browser gets a code (`CONFLICT`, `VALIDATION_ERROR`, `TIMEOUT`...), a generic message and the driver's stable code in `reason` (`UNIQUE_VIOLATION`, `INVALID_VALUE`...), never the server's text nor a value. The server log keeps the driver's code and message, without values. If the connection drops during the `COMMIT` of a PostgreSQL write, nobody knows whether it was applied: the Studio answers `409` with `reason = COMMIT_UNKNOWN`, does not offer a retry, and asks you to reload the table and check
- Rejections for the request limit or the lockout are logged **once** per window or per lockout, not on every request
- The page is served with a strict CSP (scripts and styles limited to a per-load nonce) and row data is always inserted as text: a value stored by a player cannot run a script in your browser. JSON responses and `404`s carry `Content-Security-Policy: default-src 'none'`, and every response carries `Cross-Origin-Resource-Policy: same-origin`, `Cross-Origin-Opener-Policy: same-origin` and `Permissions-Policy: camera=(), microphone=(), geolocation=()`

:::caution
OrvexORM Studio is a **development tool**. While it runs, anyone with the token **and** an allowed address has full access to your database. The token is regenerated on every start, but the safest habit is to stop the studio (`orvexstudio stop`) as soon as you're done.
:::

## Features

### View all tables

The left panel lists the tables of the current schema (the database of the connection string on MySQL, `current_schema()` on PostgreSQL), with their row counts. Each count is read once, when the page loads, then again only when you open the table or add or delete a row in it from the Studio: the others may be out of date until you reload the page. Views are not listed. Click a table to display its content.

### Browse data

- **Pagination**: navigate page by page (10, 25, 50 or 100 rows per page)
- **Sorting**: click on a column header to sort (ASC/DESC)
- **Filters**: filter data by column with operators `=`, `!=`, `>`, `<`, `LIKE`, `IS NULL`, etc. `LIKE` searches the text as typed (`%` and `_` count as characters) **ignoring case**, on all three databases. `=` and `!=` on a text column (`VARCHAR`, `CHAR`, `TEXT`) ignore case too, like the MySQL collations (`LOWER()` on PostgreSQL). A PostgreSQL `uuid` column is compared as is (the type already ignores case). A JSON column cannot be sorted and is only filtered with `LIKE`, `IS NULL` and `IS NOT NULL` (PostgreSQL's `json` has neither equality nor ordering)
- **Dates**: shown and typed as `YYYY-MM-DD HH:MM:SS`, in the server's local time (the driver's default zone). The milliseconds of a `DATETIME(3)` or `timestamp(3)` column are shown and kept on edit
- **Binary**: a `BLOB` or `bytea` column shows `[binary, N bytes]`, cannot be edited nor sorted, and is only filtered with `IS NULL` and `IS NOT NULL`: repeated filters on its value would read it byte by byte. A table whose primary key is binary is shown, but its rows cannot be edited or deleted in the Studio
- **Generated columns** (`GENERATED ALWAYS AS ... STORED`, `VIRTUAL`): read only, on all three databases; the server refuses to write them (`422`)

### Edit data

- **Add a row**: click "Add Row", fill in the form, and submit
- **Edit a row**: use the row's edit button to open the editor
- **Delete a row**: click the delete button (with confirmation)

The editor only sends the columns you **changed** (including a column that becomes `NULL` or stops being `NULL`). A column the game server changes while the editor is open is therefore no longer overwritten with the old value. If nothing changed, no request is sent and the "No changes to save" message is shown. There is no lock: if two people change the same column, the last write wins.

If the row no longer exists (deleted in the meantime by the game or by someone else), the edit or the deletion gets a `404` with the `NOT_FOUND` code: the Studio shows the error, closes the editor and reloads the grid. An edit that changes no value of an existing row still succeeds, with `affectedRows = 1`: the driver counts the rows found. An insert returns the generated id (`RETURNING` on PostgreSQL).

Form fields automatically adapt to the column type:

| MySQL / MariaDB type | PostgreSQL type | Field |
|---|---|---|
| VARCHAR, CHAR | `character varying`, `uuid` | Text input |
| TEXT, JSON, SET | `text`, `json`, `jsonb` | Text area |
| INT, BIGINT, FLOAT, DOUBLE, DECIMAL | `integer`, `bigint`, `real`, `double precision`, `numeric` | Number input |
| TINYINT(1), BIT(1) | `boolean` | Checkbox; number field if the value is not 0, 1, `true`, `false` or `NULL` (for example 3 or -1), so it is not rewritten to 0 |
| DATE | `date` | Date picker |
| DATETIME, TIMESTAMP | `timestamp`, `timestamptz` | Date + time picker |
| ENUM | — | Dropdown (values read from the column type) |
| BLOB, BINARY | `bytea` | Read only |

On PostgreSQL, a column declared `ENUM` by an OrvexORM migration is a `VARCHAR` with a `CHECK` constraint: it is edited in a text input, and a value outside the list gets `422`.

### View schema

The "Schema" tab displays the table structure (columns, types, keys, default values), read by the same introspection as [`ORM.introspect`](/docs/api/orm): same shape on all three databases.

### Query log

"Query log", at the top of the left panel, lists the latest statements the driver ran while the Studio runs, newest first: time, resource that sent the statement, duration (pool wait included), rows returned (or rows found for a write, or the error code of a failure) and SQL. A batch adds one line per query: each shows its query's own time, and the first also counts the pool wait; if the batch fails, its failing query's line shows the whole batch up to the failure. A batch that fails without a failing query (pool full, database unreachable, invalid options, failed `COMMIT`) gets a single line, `batch of N statements`. You can filter by resource, search the SQL and sort by duration. "Refresh" reloads the list.

- The driver keeps the **last 500 statements** in memory, and only while a Studio session runs: `orvexstudio` starts the log, `orvexstudio stop` or the expiry of the token clears it. The driver turns it off by itself after 30 minutes, even if nobody stops the Studio. Nothing is written to disk
- The SQL is shown with its `?` placeholders, **never the parameter values**. The driver keeps in memory the first **2048 characters** of each statement, whitespace collapsed. When it serves the log, the Studio masks the credential literals written into the SQL (`IDENTIFIED BY '...'`, `PASSWORD '...'`), then cuts the text to **300 characters**. A value written directly into the SQL instead of a bound parameter does show: one more reason to always bind values
- The log covers statements, the queries of a batch (one line each) and the queries of interactive transactions, whatever the resource, the Studio's own included (resource `orvexorm`)
- Statements that take as long as [`orvex_slow_query_ms`](/docs/guides/connection) or longer are highlighted and marked "slow". Without that convar, nothing is highlighted
- The log is served on `GET /api/queries`, behind the same token and allowlist as the rest of the Studio. Only the `orvexorm` resource can start, stop or read it in the driver: another resource that calls the `queryLog` export gets `PERMISSION_DENIED`
- A custom driver without a query log leaves the page empty, with a message saying so

## Keyboard shortcuts

| Shortcut | Action |
|---|---|
| `Escape` | Close modal |

## Customizing `studio.html`

The page is served with a CSP without `'unsafe-inline'`. If you edit `studio.html`:

- do not add inline `onclick` / `style` attributes: they would be blocked;
- keep the `{{NONCE}}` placeholder on the `<script>` and `<style>` tags (`<script nonce="{{NONCE}}">`), replaced on every load by a random nonce;
- never insert a row value with `innerHTML`: use `textContent` or `.value`.

Since 2.0, `GET /api/tables/:table/schema` returns `{ schema, primaryKey }`. Each column has the fields `name`, `rawType`, `type` (logical type: `string`, `integer`, `boolean`, `datetime`...), `nullable`, `default`, `defaultIsExpression`, `primary`, `autoIncrement`, `generated` and `enumValues`, instead of the `DESCRIBE` fields (`Field`, `Type`, `Null`, `Key`, `Default`, `Extra`). An error carries `error.code`, `error.message` and, for a database error, `error.reason`.
