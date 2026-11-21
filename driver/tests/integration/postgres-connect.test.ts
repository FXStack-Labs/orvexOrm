// driver/tests/integration/postgres-connect.test.ts
// PostgreSQL 14 and 17 (plan J5): SCRAM-SHA-256 and md5, cleartext only over verified TLS,
// the TLS matrix (local clear, remote verify-full / verify-ca / require, wrong CA), the
// session parameters sent at startup, and a role that turns standard_conforming_strings off.

import { beforeAll, describe, expect, test } from "bun:test";
import type { PostgresConnection } from "../../src/postgres/connection";
import { DriverError } from "../../src/protocol/envelope";
import {
  assertPgServersUp,
  CLEAR,
  connectPgUrl,
  MD5,
  PG_SERVERS,
  PG_TLS_ONLY,
  pgLocalUrl,
  pgRemoteUrl,
  SC_OFF,
  SCRAM,
} from "./pg-servers";
import { CA, OTHER_CA } from "./servers";

beforeAll(assertPgServersUp);

async function codeOf(promise: Promise<unknown>): Promise<string> {
  try {
    const connection = (await promise) as PostgresConnection;
    connection.close();
  } catch (error) {
    if (error instanceof DriverError) return error.code;
    throw error;
  }
  return "connected";
}

async function withConnection<T>(url: string, use: (connection: PostgresConnection) => Promise<T>): Promise<T> {
  const connection = await connectPgUrl(url);
  try {
    return await use(connection);
  } finally {
    connection.close();
  }
}

async function setting(connection: PostgresConnection, name: string): Promise<unknown> {
  const { rows } = await connection.query("SELECT current_setting(?) AS v", [name]);
  return rows[0]?.v;
}

describe.each(PG_SERVERS)("$service", (server) => {
  describe("authentication", () => {
    test("SCRAM-SHA-256, local, clear text", async () => {
      await withConnection(pgLocalUrl(server, SCRAM), async (connection) => {
        expect(connection.authMethod).toBe("scram-sha-256");
        expect(connection.tls).toBe(false);
        expect(connection.serverVersion.startsWith(`${server.major}.`)).toBe(true);
        await connection.ping();
      });
    });

    test("md5 for a role whose password is stored as md5", async () => {
      await withConnection(pgLocalUrl(server, MD5), async (connection) => {
        expect(connection.authMethod).toBe("md5");
      });
    });

    test("a wrong password is AUTH_FAILED", async () => {
      expect(await codeOf(connectPgUrl(pgLocalUrl(server, { ...SCRAM, password: "wrong" })))).toBe("AUTH_FAILED");
      expect(await codeOf(connectPgUrl(pgLocalUrl(server, { ...MD5, password: "wrong" })))).toBe("AUTH_FAILED");
    });

    test("cleartext password: refused by default, accepted over verified TLS with allowCleartextPassword", async () => {
      expect(await codeOf(connectPgUrl(pgLocalUrl(server, CLEAR)))).toBe("AUTH_UNSUPPORTED");
      const url = pgRemoteUrl(server, CLEAR, `sslmode=verify-full&${CA}&allowCleartextPassword=true`);
      await withConnection(url, async (connection) => {
        expect(connection.authMethod).toBe("password");
        expect(connection.tls).toBe(true);
      });
    });

    test("a role allowed only over TLS (pg_hba hostssl) is refused in clear text", async () => {
      expect(await codeOf(connectPgUrl(pgLocalUrl(server, PG_TLS_ONLY)))).toBe("AUTH_FAILED");
      await withConnection(pgLocalUrl(server, PG_TLS_ONLY, `sslmode=verify-full&${CA}`), async (connection) => {
        expect(connection.tls).toBe(true);
      });
    });
  });

  describe("TLS", () => {
    test("remote host: verify-full with the test CA", async () => {
      await withConnection(pgRemoteUrl(server, SCRAM, CA), async (connection) => {
        expect(connection.tls).toBe(true);
        const { rows } = await connection.query("SELECT ssl FROM pg_stat_ssl WHERE pid = pg_backend_pid()");
        expect(rows).toEqual([{ ssl: true }]);
      });
    });

    test("remote host: verify-ca, and require without verification", async () => {
      expect(await codeOf(connectPgUrl(pgRemoteUrl(server, SCRAM, `sslmode=verify-ca&${CA}`)))).toBe("connected");
      expect(await codeOf(connectPgUrl(pgRemoteUrl(server, SCRAM, "sslmode=require")))).toBe("connected");
    });

    test("remote host: the system store or another CA is TLS_CERT_INVALID", async () => {
      expect(await codeOf(connectPgUrl(pgRemoteUrl(server, SCRAM)))).toBe("TLS_CERT_INVALID");
      expect(await codeOf(connectPgUrl(pgRemoteUrl(server, SCRAM, `sslmode=verify-ca&${OTHER_CA}`)))).toBe(
        "TLS_CERT_INVALID",
      );
    });

    test("remote host in clear text is refused by the configuration (TLS_REQUIRED)", async () => {
      expect(await codeOf(connectPgUrl(pgRemoteUrl(server, SCRAM, "sslmode=disable")))).toBe("TLS_REQUIRED");
    });

    test("local host asking for TLS gets it", async () => {
      await withConnection(pgLocalUrl(server, SCRAM, `sslmode=verify-full&${CA}`), async (connection) => {
        expect(connection.tls).toBe(true);
      });
    });
  });

  describe("session parameters", () => {
    test("startup parameters and server-side limits are in force", async () => {
      await withConnection(pgLocalUrl(server, SCRAM, "timezone=utc"), async (connection) => {
        expect(await setting(connection, "application_name")).toBe("orvexorm");
        expect(await setting(connection, "standard_conforming_strings")).toBe("on");
        expect(await setting(connection, "client_encoding")).toBe("UTF8");
        expect(await setting(connection, "DateStyle")).toStartWith("ISO");
        expect(await setting(connection, "TimeZone")).toBe("UTC");
        expect(await setting(connection, "extra_float_digits")).toBe("3");
        expect(await setting(connection, "statement_timeout")).toBe("65s");
        expect(await setting(connection, "lock_timeout")).toBe("65s");
        expect(await setting(connection, "idle_in_transaction_session_timeout")).toBe("35s");
        expect(await setting(connection, "default_transaction_isolation")).toBe("read committed");
      });
    });

    test("a fixed offset reaches the server as the same instant", async () => {
      await withConnection(pgLocalUrl(server, SCRAM, "timezone=%2B02:00"), async (connection) => {
        const { rows } = await connection.query("SELECT EXTRACT(TIMEZONE FROM now())::int AS offset_seconds");
        expect(rows).toEqual([{ offset_seconds: 7200 }]);
      });
    });

    test("orvex_query_timeout=0 disables the server-side limits too", async () => {
      const connection = await connectPgUrl(pgLocalUrl(server), { orvex_query_timeout: "0" });
      try {
        expect(await setting(connection, "statement_timeout")).toBe("0");
      } finally {
        connection.close();
      }
    });

    test("a role defaulting standard_conforming_strings to off is overridden by the startup parameter", async () => {
      await withConnection(pgLocalUrl(server, SC_OFF), async (connection) => {
        expect(connection.parameter("standard_conforming_strings")).toBe("on");
        const { rows } = await connection.query("SELECT 'a\\b' AS v, ? AS w", ["x"]);
        expect(rows).toEqual([{ v: "a\\b", w: "x" }]);
      });
    });

    test("turning standard_conforming_strings off inside a query closes the connection", async () => {
      const connection = await connectPgUrl(pgLocalUrl(server));
      try {
        const error = await connection.query("SELECT set_config('standard_conforming_strings', 'off', false)").then(
          () => null,
          (caught: unknown) => caught as DriverError,
        );
        expect(error?.code).toBe("STATEMENT_UNSUPPORTED");
        expect(connection.isOpen).toBe(false);
      } finally {
        connection.destroy();
      }
    });
  });
});
