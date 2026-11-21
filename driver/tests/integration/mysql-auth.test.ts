// driver/tests/integration/mysql-auth.test.ts
// Authentication paths that depend on the server: caching_sha2_password (fast, full over
// verified TLS, full RSA on local TCP, Unix socket) on MySQL 8.0 and 8.4, unsupported
// plugins, a server without TLS.

import { beforeAll, describe, expect, test } from "bun:test";
import {
  assertServersUp,
  CA,
  connectAndPing,
  flushPrivileges,
  localUrl,
  MYSQL_SERVERS,
  MYSQL_SOCKET,
  MYSQL84,
  NATIVE,
  NO_TLS_SERVER,
  remoteUrl,
  SHA2,
  TLS_SERVERS,
} from "./servers";

beforeAll(assertServersUp);

const MARIADB104 = TLS_SERVERS.find((server) => server.service === "mariadb104");
const MARIADB114 = TLS_SERVERS.find((server) => server.service === "mariadb114");
if (MARIADB104 === undefined || MARIADB114 === undefined) throw new Error("server list");

describe.each(MYSQL_SERVERS)("$service: caching_sha2_password", (server) => {
  test("cold cache on local TCP: full authentication through RSA, then the fast path", async () => {
    flushPrivileges(server.service);
    expect((await connectAndPing(localUrl(server, SHA2))).authMethod).toBe("caching_sha2_password/full-rsa");
    expect((await connectAndPing(localUrl(server, SHA2))).authMethod).toBe("caching_sha2_password/fast");
  });

  test("cold cache over verified remote TLS: full authentication in clear inside TLS", async () => {
    flushPrivileges(server.service);
    const connection = await connectAndPing(remoteUrl(server, SHA2, `sslmode=verify-ca&${CA}`));
    expect(connection.authMethod).toBe("caching_sha2_password/full-clear");
    expect(connection.tls).toBe(true);
  });

  // Product decision recorded in ADR 0003: no password over unverified TLS, even once.
  test("cold cache over unverified remote TLS (require): AUTH_UNSUPPORTED naming the cache; warm cache: fast path", async () => {
    flushPrivileges(server.service);
    await expect(connectAndPing(remoteUrl(server, SHA2, "sslmode=require"))).rejects.toMatchObject({
      code: "AUTH_UNSUPPORTED",
      message: expect.stringContaining("cache is empty"),
    });
    await connectAndPing(remoteUrl(server, SHA2, `sslmode=verify-ca&${CA}`));
    expect((await connectAndPing(remoteUrl(server, SHA2, "sslmode=require"))).authMethod).toBe(
      "caching_sha2_password/fast",
    );
  });

  test("mysql_native_password user: the server switches from caching_sha2_password", async () => {
    expect((await connectAndPing(localUrl(server, NATIVE))).authMethod).toBe("mysql_native_password");
  });

  test("wrong password with caching_sha2_password: AUTH_FAILED", async () => {
    flushPrivileges(server.service);
    await expect(connectAndPing(localUrl(server, { user: SHA2.user, password: "nope" }))).rejects.toMatchObject({
      code: "AUTH_FAILED",
    });
  });

  test("sha256_password user: AUTH_UNSUPPORTED with the caching_sha2_password hint", async () => {
    const who = { user: "orvex_sha256", password: "sha256-secret" };
    await expect(connectAndPing(localUrl(server, who))).rejects.toMatchObject({
      code: "AUTH_UNSUPPORTED",
      message: expect.stringContaining("IDENTIFIED WITH caching_sha2_password"),
    });
  });
});

describe("MySQL 8.4: Unix socket", () => {
  test("cold cache over the Unix socket: full authentication in clear", async () => {
    flushPrivileges(MYSQL84.service);
    const url = `mysql://${SHA2.user}:${SHA2.password}@localhost/orvex_test?socketPath=${MYSQL_SOCKET}`;
    const connection = await connectAndPing(url);
    expect(connection.authMethod).toBe("caching_sha2_password/full-clear");
    expect(connection.tls).toBe(false);
  });
});

describe.each([MARIADB104, MARIADB114])("$service: unsupported plugin", (server) => {
  test("client_ed25519 user: AUTH_UNSUPPORTED with the MariaDB hint", async () => {
    const who = { user: "orvex_ed25519", password: "ed-secret" };
    await expect(connectAndPing(localUrl(server, who))).rejects.toMatchObject({
      code: "AUTH_UNSUPPORTED",
      message: expect.stringContaining("IDENTIFIED VIA mysql_native_password"),
    });
  });
});

describe("MariaDB 11.4 without TLS", () => {
  test("remote host: TLS_UNAVAILABLE", async () => {
    await expect(connectAndPing(remoteUrl(NO_TLS_SERVER, NATIVE))).rejects.toMatchObject({ code: "TLS_UNAVAILABLE" });
  });

  test("remote host with sslmode=require: TLS_UNAVAILABLE as well", async () => {
    await expect(connectAndPing(remoteUrl(NO_TLS_SERVER, NATIVE, "sslmode=require"))).rejects.toMatchObject({
      code: "TLS_UNAVAILABLE",
    });
  });

  test("remote host with sslmode=disable: refused by the configuration (TLS_REQUIRED)", async () => {
    await expect(connectAndPing(remoteUrl(NO_TLS_SERVER, NATIVE, "sslmode=disable"))).rejects.toMatchObject({
      code: "TLS_REQUIRED",
    });
  });

  test("local host: connects in clear text", async () => {
    expect((await connectAndPing(localUrl(NO_TLS_SERVER, NATIVE))).tls).toBe(false);
  });

  test("local host asking for TLS: TLS_UNAVAILABLE", async () => {
    await expect(connectAndPing(localUrl(NO_TLS_SERVER, NATIVE, "sslmode=require"))).rejects.toMatchObject({
      code: "TLS_UNAVAILABLE",
    });
  });
});

describe("local host by name", () => {
  test("localhost is resolved on the loopback only and connects", async () => {
    const url = `mysql://${NATIVE.user}:${NATIVE.password}@localhost:${MARIADB114.localPort}/orvex_test`;
    expect((await connectAndPing(url)).tls).toBe(false);
  });
});
