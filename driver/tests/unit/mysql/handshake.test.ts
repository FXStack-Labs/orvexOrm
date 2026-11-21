// driver/tests/unit/mysql/handshake.test.ts

import { describe, expect, test } from "bun:test";
import { CAPABILITIES as C, CHARSET_UTF8MB4 } from "../../../src/mysql/constants";
import {
  assertSupportedServer,
  buildHandshakeResponse,
  buildSslRequest,
  charsetFor,
  clientCapabilities,
  parseGreeting,
} from "../../../src/mysql/handshake";
import { PacketReader } from "../../../src/transport/packet-reader";
import { errPacket, greeting, MYSQL_SERVER_CAPS, NONCE } from "../../support/mysql-packets";

const FORBIDDEN =
  C.MULTI_STATEMENTS |
  C.MULTI_RESULTS |
  C.PS_MULTI_RESULTS |
  C.LOCAL_FILES |
  C.COMPRESS |
  C.ZSTD |
  C.SESSION_TRACK |
  C.QUERY_ATTRIBUTES |
  C.OPTIONAL_RESULTSET_METADATA |
  C.CONNECT_ATTRS;

const REQUIRED =
  C.PROTOCOL_41 | C.SECURE_CONNECTION | C.PLUGIN_AUTH | C.PLUGIN_AUTH_LENENC_DATA | C.TRANSACTIONS | C.DEPRECATE_EOF;

describe("parseGreeting", () => {
  test("reads a MySQL 8.4 greeting", () => {
    const parsed = parseGreeting(greeting({ version: "8.4.13", connectionId: 77 }));
    expect(parsed.serverVersion).toBe("8.4.13");
    expect(parsed.flavor).toBe("mysql");
    expect(parsed.connectionId).toBe(77);
    expect(parsed.capabilities).toBe(MYSQL_SERVER_CAPS >>> 0);
    expect(parsed.nonce.equals(NONCE)).toBe(true);
    expect(parsed.authPlugin).toBe("caching_sha2_password");
  });

  test("detects MariaDB and strips the 5.5.5- replication prefix", () => {
    const parsed = parseGreeting(
      greeting({ version: "5.5.5-10.4.34-MariaDB-1:10.4.34", plugin: "mysql_native_password" }),
    );
    expect(parsed.flavor).toBe("mariadb");
    expect(parsed.serverVersion).toBe("10.4.34-MariaDB-1:10.4.34");
  });

  test("detects MariaDB 11 without the prefix", () => {
    expect(parseGreeting(greeting({ version: "11.4.13-MariaDB-ubu2404" })).flavor).toBe("mariadb");
  });

  test("an ERR greeting (too many connections) is CONNECT_FAILED, retryable, with the server text in dbMessage", () => {
    const run = () => parseGreeting(errPacket(1040, "08004", "Too many connections"));
    expect(run).toThrow(
      expect.objectContaining({
        code: "CONNECT_FAILED",
        details: expect.objectContaining({ dbCode: 1040, retryable: true, dbMessage: "Too many connections" }),
      }),
    );
  });

  test("an ERR greeting without SQL state (host blocked) is CONNECT_FAILED", () => {
    const payload = Buffer.concat([Buffer.from([0xff, 0x69, 0x04]), Buffer.from("Host is blocked")]);
    expect(() => parseGreeting(payload)).toThrow(expect.objectContaining({ code: "CONNECT_FAILED" }));
  });

  test("an ERR greeting before a TLS upgrade carries neither the server text nor its error class", () => {
    let caught: unknown;
    try {
      parseGreeting(errPacket(1045, "28000", "Access denied: injected text"), { encrypted: true });
    } catch (error) {
      caught = error;
    }
    expect(caught).toMatchObject({ code: "CONNECT_FAILED", details: { dbCode: 1045, retryable: true } });
    expect((caught as { details: Record<string, unknown> }).details.dbMessage).toBeUndefined();
    expect((caught as { details: Record<string, unknown> }).details.sqlState).toBeUndefined();
    expect(String((caught as Error).message)).not.toContain("injected");
  });

  test("a scramble of another length than 20 bytes is a protocol error", () => {
    const payload = greeting({ nonce: Buffer.alloc(32, 0x41) });
    expect(() => parseGreeting(payload)).toThrow(expect.objectContaining({ code: "PROTOCOL_ERROR" }));
  });

  test("another protocol version is a protocol error", () => {
    const payload = greeting();
    payload[0] = 9;
    expect(() => parseGreeting(payload)).toThrow(expect.objectContaining({ code: "PROTOCOL_ERROR" }));
  });

  test("a truncated greeting is a protocol error", () => {
    expect(() => parseGreeting(greeting().subarray(0, 20))).toThrow(
      expect.objectContaining({ code: "PROTOCOL_ERROR" }),
    );
  });

  test.each([
    ["PROTOCOL_41", C.PROTOCOL_41],
    ["SECURE_CONNECTION", C.SECURE_CONNECTION],
    ["PLUGIN_AUTH", C.PLUGIN_AUTH],
    ["DEPRECATE_EOF", C.DEPRECATE_EOF],
  ])("a server without %s is refused", (_name, flag) => {
    const payload = greeting({ capabilities: MYSQL_SERVER_CAPS & ~flag });
    expect(() => clientCapabilities(parseGreeting(payload).capabilities, { tls: false, database: true })).toThrow(
      expect.objectContaining({ code: "PROTOCOL_ERROR" }),
    );
  });
});

describe("assertSupportedServer", () => {
  test.each([
    ["8.0.36", "mysql"],
    ["8.4.13", "mysql"],
    ["9.1.0", "mysql"],
    ["10.4.34-MariaDB-1:10.4.34", "mariadb"],
    ["10.11.9-MariaDB", "mariadb"],
    ["11.4.13-MariaDB-ubu2404", "mariadb"],
  ] as const)("accepts %s", (serverVersion, flavor) => {
    expect(() => assertSupportedServer({ serverVersion, flavor })).not.toThrow();
  });

  test.each([
    ["5.7.44", "mysql"],
    ["5.6.51-log", "mysql"],
    ["10.3.39-MariaDB", "mariadb"],
    ["10.2.44-MariaDB-log", "mariadb"],
    ["not-a-version", "mysql"],
  ] as const)("refuses %s with the minimum versions in the message", (serverVersion, flavor) => {
    expect(() => assertSupportedServer({ serverVersion, flavor })).toThrow(
      expect.objectContaining({
        code: "CONNECT_FAILED",
        message: expect.stringContaining("MySQL 8.0 or MariaDB 10.4"),
        details: expect.objectContaining({ retryable: false }),
      }),
    );
  });

  test("works from parsed greetings, MariaDB prefix included", () => {
    expect(() => assertSupportedServer(parseGreeting(greeting({ version: "5.7.44" })))).toThrow();
    expect(() => assertSupportedServer(parseGreeting(greeting({ version: "5.5.5-10.3.39-MariaDB" })))).toThrow();
    expect(() => assertSupportedServer(parseGreeting(greeting({ version: "5.5.5-10.4.34-MariaDB" })))).not.toThrow();
  });
});

describe("clientCapabilities", () => {
  test("announces the required flags and FOUND_ROWS, never the forbidden ones", () => {
    const caps = clientCapabilities(MYSQL_SERVER_CAPS >>> 0, { tls: false, database: true });
    expect(caps & REQUIRED).toBe(REQUIRED);
    expect(caps & C.FOUND_ROWS).toBe(C.FOUND_ROWS);
    expect(caps & C.CONNECT_WITH_DB).toBe(C.CONNECT_WITH_DB);
    expect(caps & FORBIDDEN).toBe(0);
    expect(caps & C.SSL).toBe(0);
  });

  test("adds SSL only when the TLS policy asks for it", () => {
    expect(clientCapabilities(MYSQL_SERVER_CAPS >>> 0, { tls: true, database: false }) & C.SSL).toBe(C.SSL);
  });

  test("leaves CONNECT_WITH_DB out without a database", () => {
    expect(clientCapabilities(MYSQL_SERVER_CAPS >>> 0, { tls: false, database: false }) & C.CONNECT_WITH_DB).toBe(0);
  });

  // Numeric literals from the protocol documentation, not from CAPABILITIES: a wrong bit
  // value in constants.ts must fail here.
  test("is the exact expected mask", () => {
    expect(clientCapabilities(MYSQL_SERVER_CAPS >>> 0, { tls: false, database: false })).toBe(0x0128a202);
    expect(clientCapabilities(MYSQL_SERVER_CAPS >>> 0, { tls: true, database: true })).toBe(0x0128aa0a);
  });
});

describe("charsetFor", () => {
  test("utf8mb4: 255 on MySQL 8, 45 on MariaDB", () => {
    expect(charsetFor("mysql")).toBe(CHARSET_UTF8MB4.mysql);
    expect(CHARSET_UTF8MB4.mysql).toBe(255);
    expect(charsetFor("mariadb")).toBe(45);
  });
});

describe("buildSslRequest", () => {
  test("is 32 bytes: capabilities, max packet, charset, 23 zero bytes", () => {
    const caps = (REQUIRED | C.SSL) >>> 0;
    const payload = buildSslRequest(caps, 255);
    expect(payload.length).toBe(32);
    const reader = new PacketReader(payload);
    expect(reader.u32()).toBe(caps);
    expect(reader.u32()).toBe(0x01000000);
    expect(reader.u8()).toBe(255);
    expect([...reader.rest()]).toEqual(new Array(23).fill(0));
  });
});

describe("buildHandshakeResponse", () => {
  test("lays out HandshakeResponse41 with a length-encoded auth response", () => {
    const caps = (REQUIRED | C.CONNECT_WITH_DB) >>> 0;
    const payload = buildHandshakeResponse({
      capabilities: caps,
      charset: 45,
      user: "orvex",
      authResponse: Buffer.from([1, 2, 3]),
      database: "game",
      authPlugin: "mysql_native_password",
    });
    const reader = new PacketReader(payload);
    expect(reader.u32()).toBe(caps);
    expect(reader.u32()).toBe(0x01000000);
    expect(reader.u8()).toBe(45);
    expect([...reader.bytes(23)]).toEqual(new Array(23).fill(0));
    expect(reader.nulString()).toBe("orvex");
    expect([...reader.lenencBytes()]).toEqual([1, 2, 3]);
    expect(reader.nulString()).toBe("game");
    expect(reader.nulString()).toBe("mysql_native_password");
    expect(reader.atEnd()).toBe(true);
  });

  test("omits the database without CONNECT_WITH_DB", () => {
    const payload = buildHandshakeResponse({
      capabilities: REQUIRED >>> 0,
      charset: 255,
      user: "u",
      authResponse: Buffer.alloc(0),
      database: null,
      authPlugin: "caching_sha2_password",
    });
    const reader = new PacketReader(payload);
    reader.bytes(32);
    expect(reader.nulString()).toBe("u");
    expect(reader.lenencBytes().length).toBe(0);
    expect(reader.nulString()).toBe("caching_sha2_password");
  });

  test("refuses a user name with a NUL byte", () => {
    const build = () =>
      buildHandshakeResponse({
        capabilities: REQUIRED >>> 0,
        charset: 255,
        user: "a\0b",
        authResponse: Buffer.alloc(0),
        database: null,
        authPlugin: "mysql_native_password",
      });
    expect(build).toThrow();
  });
});
