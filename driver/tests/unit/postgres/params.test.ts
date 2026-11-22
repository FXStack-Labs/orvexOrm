// driver/tests/unit/postgres/params.test.ts
// PostgreSQL connection parameters from the loaded configuration: endpoint, credentials,
// result settings and the server-side limits set above the driver's own timeouts.

import { describe, expect, test } from "bun:test";
import { loadDriverConfig, requireConfig } from "../../../src/config/load";
import { postgresConnectParams, SERVER_TIMEOUT_MARGIN_MS } from "../../../src/postgres/params";

function config(url: string, convars: Record<string, string> = {}) {
  const values: Record<string, string> = { orvex_connection_string: url, ...convars };
  return requireConfig(loadDriverConfig((name) => values[name] ?? ""));
}

describe("postgresConnectParams", () => {
  test("maps the endpoint, credentials, TLS policy, results and the SCRAM cache", () => {
    const cache = new Map<string, Buffer>();
    const ca = Buffer.from("CA");
    const params = postgresConnectParams(
      config("postgres://app:p%40ss@db.example.com:5433/game?connectTimeout=4000&timezone=utc&maxRows=5"),
      ca,
      cache,
    );
    expect(params.endpoint).toEqual({ kind: "tcp", host: "db.example.com", port: 5433 });
    expect(params.user).toBe("app");
    expect(params.password()).toBe("p@ss");
    expect(params.database).toBe("game");
    expect(params.tls.mode).toBe("verify-full");
    expect(params.ca).toBe(ca);
    expect(params.connectTimeoutMs).toBe(4000);
    expect(params.results).toMatchObject({ timezone: "utc", maxRows: 5 });
    expect(params.scramCache).toBe(cache);
    expect(params.allowCleartextPassword).toBe(false);
  });

  test("sets the server-side limits a margin above the driver's timeouts", () => {
    const params = postgresConnectParams(
      config("postgres://app:p@127.0.0.1/game", { orvex_query_timeout: "20000", orvex_transaction_timeout: "45000" }),
      undefined,
    );
    expect(params.session).toEqual({
      statementTimeoutMs: 20000 + SERVER_TIMEOUT_MARGIN_MS,
      lockTimeoutMs: 20000 + SERVER_TIMEOUT_MARGIN_MS,
      idleInTransactionTimeoutMs: 45000 + SERVER_TIMEOUT_MARGIN_MS,
      isolationLevel: "READ COMMITTED",
    });
  });

  test("no query timeout leaves statement_timeout and lock_timeout off", () => {
    const params = postgresConnectParams(
      config("postgres://app:p@127.0.0.1/game", { orvex_query_timeout: "0" }),
      undefined,
    );
    expect(params.session).toMatchObject({ statementTimeoutMs: 0, lockTimeoutMs: 0 });
  });

  test("refuses a MySQL configuration", () => {
    expect(() => postgresConnectParams(config("mysql://app:p@127.0.0.1/game"), undefined)).toThrow("another dialect");
  });

  test("keeps the password out of the enumerable fields", () => {
    const params = postgresConnectParams(config("postgres://app:sentinel-pass@127.0.0.1/game"), undefined);
    expect(JSON.stringify(params)).not.toContain("sentinel-pass");
  });
});
