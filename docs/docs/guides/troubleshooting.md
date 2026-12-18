---
sidebar_position: 12
title: "Troubleshooting the database connection — FiveM Lua ORM"
sidebar_label: "Troubleshooting"
description: "What to do when OrvexORM cannot connect: host not found, port closed, firewall, connection string refused, password refused, authentication method, TLS and server version."
---

# Troubleshooting

When the database does not answer, the `orvexorm` resource prints one line in the console, once: `waiting for the database (CODE: message)` while it waits at startup, then `database connection failed (CODE: message)` if the failures go on. The code says which section below applies. Type `orvexorm status` for the current state of the pool.

These lines never show the connection string, the password or the host: compare them with your own `orvex_connection_string`.

## The database cannot be reached

`CONNECT_FAILED` gives the system error in brackets, followed by a hint:

| In the message | Likely cause | What to do |
|---|---|---|
| `ENOTFOUND` | The host name does not resolve | Check the spelling of the host; a Docker service name only resolves inside the same Docker network |
| `EAI_AGAIN` | The DNS lookup failed or timed out | Check the host, then the DNS of the machine that runs FXServer |
| `ECONNREFUSED` | Nothing listens on that port or socket | Start the database, check the port (3306 for MySQL and MariaDB, 5432 for PostgreSQL) and that it listens on the address you target, not only on `127.0.0.1`; with a socket, check `socketPath` |
| `ETIMEDOUT` | The host does not answer | Check the host, then the firewall of both machines and of the host provider |
| `EHOSTUNREACH`, `ENETUNREACH` | No route to that address | Check the address and the network of the FXServer machine |
| `ENOENT` | No socket file at that path | Check `socketPath` and that the database runs |

`CONNECT_TIMEOUT` means the connection did not open within `connectTimeout`: usually a firewall that drops the packets, or the wrong address.

A database in another container, on the local network or behind a private IP is remote: it needs TLS, see [Docker and local network](./connection.md#docker-and-local-network).

## The connection string is refused

`CONFIG_INVALID` gives the position of the faulty part and, for a known option, its name. It never repeats a value.

Special characters in a URL password must be percent-encoded: `%` becomes `%25`, `@` `%40`, `/` `%2F` and `?` `%3F`. The options start at the first `?`: an unencoded `?` cuts the password, and what follows can be read as the host. When the part after the first `?` holds an `@`, a refusal ends with that hint, and a string that still parses gets the warning `an unknown option holds an '@'`. Encode the `?`, then `restart orvexorm`.

The key=value form (`user=fivem;password=...;host=...`) has no such trap for `?`, `@` or `/`. See [the connection string](./connection.md#the-connection-string).

## The login is refused

- `AUTH_FAILED`: the user or the password is wrong, or the user may not connect from this machine (on MySQL and MariaDB, an account is `'user'@'host'`). After the fix, `restart orvexorm`: the pool would otherwise wait 5 min before trying again.
- `AUTH_UNSUPPORTED`: the account uses an authentication method OrvexORM does not handle. The message gives the `ALTER USER` statement for your server: `caching_sha2_password` on MySQL, `mysql_native_password` on MariaDB. On MySQL, do not switch back to `mysql_native_password`: 8.4 disables it by default and 9.0 removed it. The accepted methods are listed in [Authentication](./connection.md#authentication).

## TLS errors

- `TLS_REQUIRED`: the host is remote and `sslmode` accepts clear text. Enable TLS.
- `TLS_UNAVAILABLE`: the server does not offer TLS. Enable it on the database.
- `TLS_CERT_INVALID`: the certificate is not trusted or names another host. For a self-signed certificate, use `sslmode=verify-ca` with `sslrootcert`.

Everything is in [TLS](./connection.md#tls).

## The server version is refused

MySQL older than 8.0, MariaDB older than 10.4 and PostgreSQL older than 14 are refused at connection time with `CONNECT_FAILED`, whose message names the minimum version ("... or later is required" or "... is not supported"). MySQL and MariaDB are checked before any credential is sent; PostgreSQL only reports its version after login, so it is checked right after. Upgrade the database.

## Still stuck

Every code, with its cause, is in [Error codes](./errors.md). For pool waits and hitches once connected, see [Operations and incidents](./connection.md#operations-and-incidents).
