// driver/tests/unit/mysql/params.test.ts

import { describe, expect, test } from "bun:test";
import { loadDriverConfig, requireConfig } from "../../../src/config/load";
import { mysqlConnectParams } from "../../../src/mysql/params";

function config(url: string) {
  return requireConfig(loadDriverConfig((name) => (name === "orvex_connection_string" ? url : "")));
}

describe("mysqlConnectParams", () => {
  test("maps the endpoint, credentials, TLS policy and connect timeout", () => {
    const params = mysqlConnectParams(
      config("mysql://orvex:p%40ss@db.example.com:3307/game?connectTimeout=5000"),
      undefined,
    );
    expect(params.endpoint).toEqual({ kind: "tcp", host: "db.example.com", port: 3307 });
    expect(params.user).toBe("orvex");
    expect(params.password()).toBe("p@ss");
    expect(params.database).toBe("game");
    expect(params.tls.mode).toBe("verify-full");
    expect(params.connectTimeoutMs).toBe(5000);
    expect(params.ca).toBeUndefined();
  });

  test("maps the result settings (time zone and size limits)", () => {
    const params = mysqlConnectParams(config("mysql://u:p@127.0.0.1/db?timezone=utc&maxRows=10"), undefined);
    expect(params.results).toEqual({ timezone: "utc", maxRows: 10, maxResultBytes: 128 * 1024 * 1024 });
  });

  test("passes the CA content through", () => {
    const ca = Buffer.from("CA");
    const params = mysqlConnectParams(config("mysql://u:p@127.0.0.1/db?sslmode=verify-ca&sslrootcert=ca.pem"), ca);
    expect(params.ca).toBe(ca);
    expect(params.tls.mode).toBe("verify-ca");
  });

  test("keeps the password out of the enumerable fields", () => {
    const params = mysqlConnectParams(config("mysql://u:sentinel-pass@localhost/db"), undefined);
    expect(JSON.stringify(params)).not.toContain("sentinel-pass");
  });

  test("refuses a PostgreSQL configuration", () => {
    expect(() => mysqlConnectParams(config("postgres://u:p@localhost/db"), undefined)).toThrow(
      expect.objectContaining({ code: "INTERNAL_ERROR" }),
    );
  });
});
