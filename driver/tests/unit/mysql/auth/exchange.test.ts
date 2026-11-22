// driver/tests/unit/mysql/auth/exchange.test.ts

import { describe, expect, test } from "bun:test";
import { type AuthContext, SUPPORTED_PLUGINS, startAuth } from "../../../../src/mysql/auth";
import { xorWith } from "../../../../src/mysql/auth/xor";
import { NONCE, nativeMatches, sha2Matches } from "../../../support/mysql-packets";

const PASSWORD = "s3cret-sentinel";

function context(overrides: Partial<AuthContext> = {}): AuthContext {
  return { password: () => PASSWORD, secureTransport: false, rsaAllowed: false, flavor: "mysql", ...overrides };
}

const FAST_OK = Buffer.from([0x03]);
const FULL_AUTH = Buffer.from([0x04]);

describe("startAuth", () => {
  test("supports exactly mysql_native_password and caching_sha2_password", () => {
    expect([...SUPPORTED_PLUGINS].sort()).toEqual(["caching_sha2_password", "mysql_native_password"]);
  });

  test("mysql_native_password answers the scramble and accepts no extra data", () => {
    const exchange = startAuth("mysql_native_password", context(), NONCE);
    expect(nativeMatches(exchange.initialResponse, PASSWORD, NONCE)).toBe(true);
    expect(exchange.method()).toBe("mysql_native_password");
    expect(() => exchange.onMoreData(Buffer.from([0x03]))).toThrow(expect.objectContaining({ code: "PROTOCOL_ERROR" }));
  });

  test("caching_sha2_password fast path", () => {
    const exchange = startAuth("caching_sha2_password", context(), NONCE);
    expect(sha2Matches(exchange.initialResponse, PASSWORD, NONCE)).toBe(true);
    expect(exchange.onMoreData(FAST_OK)).toBeNull();
    expect(exchange.method()).toBe("caching_sha2_password/fast");
  });

  test("caching_sha2_password full auth sends the password in clear over a secure transport", () => {
    const exchange = startAuth("caching_sha2_password", context({ secureTransport: true }), NONCE);
    expect(exchange.onMoreData(FULL_AUTH)?.toString()).toBe(`${PASSWORD}\0`);
    expect(exchange.method()).toBe("caching_sha2_password/full-clear");
  });

  test("caching_sha2_password full auth on local TCP asks for the RSA public key", () => {
    const exchange = startAuth("caching_sha2_password", context({ rsaAllowed: true }), NONCE);
    expect([...(exchange.onMoreData(FULL_AUTH) ?? [])]).toEqual([0x02]);
  });

  test("a secure transport wins over RSA", () => {
    const exchange = startAuth("caching_sha2_password", context({ rsaAllowed: true, secureTransport: true }), NONCE);
    expect(exchange.onMoreData(FULL_AUTH)?.toString()).toBe(`${PASSWORD}\0`);
  });

  test("full auth without a secure transport nor RSA is refused, without the password in the message", () => {
    const exchange = startAuth("caching_sha2_password", context(), NONCE);
    let caught: unknown;
    try {
      exchange.onMoreData(FULL_AUTH);
    } catch (error) {
      caught = error;
    }
    // The server cache refills as soon as another client logs in: not permanent (A-07).
    expect(caught).toMatchObject({ code: "AUTH_UNSUPPORTED", details: { retryable: true } });
    const message = String((caught as Error).message);
    expect(message).not.toContain(PASSWORD);
    expect(message).toContain("verify-ca");
    // Says why it happens now and not on the next attempt: the server cache is empty.
    expect(message).toContain("cache");
    expect(message).not.toContain("mysql_native_password");
  });

  test("an unexpected caching_sha2 status byte is a protocol error", () => {
    const exchange = startAuth("caching_sha2_password", context(), NONCE);
    expect(() => exchange.onMoreData(Buffer.from([0x07]))).toThrow(expect.objectContaining({ code: "PROTOCOL_ERROR" }));
  });

  // mysql_native_password is disabled by default on MySQL 8.4 and gone in 9.0: never hint it there.
  test.each(["sha256_password", "mysql_clear_password", "authentication_ldap_simple"])(
    "MySQL: %s is AUTH_UNSUPPORTED with the caching_sha2_password hint",
    (plugin) => {
      let message = "";
      try {
        startAuth(plugin, context({ flavor: "mysql" }), NONCE);
      } catch (error) {
        expect(error).toMatchObject({ code: "AUTH_UNSUPPORTED" });
        message = (error as Error).message;
      }
      expect(message).toContain("IDENTIFIED WITH caching_sha2_password");
      expect(message).not.toContain("mysql_native_password");
    },
  );

  test.each(["client_ed25519", "parsec", "auth_gssapi_client", "dialog"])(
    "MariaDB: %s is AUTH_UNSUPPORTED with the IDENTIFIED VIA mysql_native_password hint",
    (plugin) => {
      expect(() => startAuth(plugin, context({ flavor: "mariadb" }), NONCE)).toThrow(
        expect.objectContaining({
          code: "AUTH_UNSUPPORTED",
          message: expect.stringContaining("IDENTIFIED VIA mysql_native_password"),
        }),
      );
    },
  );

  test.each([
    ["an empty", 0],
    ["a short", 8],
    ["a long", 21],
  ])("%s scramble is a protocol error before any response is computed", (_name, length) => {
    for (const plugin of SUPPORTED_PLUGINS) {
      expect(() => startAuth(plugin, context(), Buffer.alloc(length, 0x41))).toThrow(
        expect.objectContaining({ code: "PROTOCOL_ERROR" }),
      );
    }
  });

  test("an unsupported plugin wins over a scramble length it may legitimately use", () => {
    expect(() => startAuth("client_ed25519", context({ flavor: "mariadb" }), Buffer.alloc(32))).toThrow(
      expect.objectContaining({ code: "AUTH_UNSUPPORTED" }),
    );
  });
});

describe("xorWith", () => {
  test("repeats the key over the data", () => {
    expect([...xorWith(Buffer.from([1, 2, 3]), Buffer.from([1, 0]))]).toEqual([0, 2, 2]);
  });

  test("refuses an empty key", () => {
    expect(() => xorWith(Buffer.from([1]), Buffer.alloc(0))).toThrow();
  });
});
