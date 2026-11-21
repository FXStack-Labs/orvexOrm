// driver/tests/support/pg-connect-params.ts
// Connection parameters aimed at a fake PostgreSQL server on 127.0.0.1.

import type { TlsPolicy } from "../../src/config/tls-policy";
import type { PgConnectParams } from "../../src/postgres/connection";

export const LOCAL_CLEAR: TlsPolicy = { mode: "none", local: true, verified: false, peerCheck: "loopback" };
export const LOCAL_REQUIRE: TlsPolicy = {
  mode: "require",
  local: true,
  verified: false,
  peerCheck: "loopback",
  rootCert: null,
};

export const PASSWORD = "S3ntinel-Pa55";

export function pgParams(port: number, overrides: Partial<PgConnectParams> = {}): PgConnectParams {
  return {
    endpoint: { kind: "tcp", host: "127.0.0.1", port },
    user: "app",
    password: () => PASSWORD,
    database: "game",
    tls: LOCAL_CLEAR,
    connectTimeoutMs: 2000,
    results: { timezone: "utc", maxRows: 1000, maxResultBytes: 1024 * 1024 },
    session: {
      statementTimeoutMs: 61_000,
      lockTimeoutMs: 61_000,
      idleInTransactionTimeoutMs: 35_000,
      isolationLevel: "READ COMMITTED",
    },
    cancelGraceMs: 1000,
    ...overrides,
  };
}
