// driver/src/postgres/params.ts
// Connection parameters of one PostgreSQL connection, from the loaded configuration. The
// server-side limits (statement_timeout, lock_timeout) sit a little above the driver's
// own query timeout: the driver times out and cancels first, the server only bounds a
// query whose client is gone. idle_in_transaction_session_timeout bounds a transaction
// left open by a lost client.

import type { DriverConfig } from "../config/load";
import { DriverError } from "../protocol/envelope";
import type { ScramCache } from "./auth/scram-sha-256";
import type { PgConnectParams, PgSessionSettings } from "./startup";

/** How far above the driver's own timeouts the server-side ones are set. */
export const SERVER_TIMEOUT_MARGIN_MS = 5000;

function sessionSettings(config: DriverConfig): PgSessionSettings {
  const { queryTimeoutMs, transactionTimeoutMs, isolationLevel } = config.settings;
  const statementTimeoutMs = queryTimeoutMs > 0 ? queryTimeoutMs + SERVER_TIMEOUT_MARGIN_MS : 0;
  return {
    statementTimeoutMs,
    lockTimeoutMs: statementTimeoutMs,
    idleInTransactionTimeoutMs: transactionTimeoutMs + SERVER_TIMEOUT_MARGIN_MS,
    isolationLevel,
  };
}

export function postgresConnectParams(
  config: DriverConfig,
  ca: Buffer | undefined,
  scramCache?: ScramCache,
  onCancelFailure?: (reason: string) => void,
): PgConnectParams {
  const { connection, options } = config;
  if (connection.dialect !== "postgres") {
    throw new DriverError("INTERNAL_ERROR", "PostgreSQL connection parameters asked for another dialect");
  }
  return {
    endpoint: connection.endpoint,
    user: connection.user,
    password: connection.password,
    database: connection.database,
    tls: config.tls,
    ca,
    connectTimeoutMs: options.connectTimeoutMs,
    results: { timezone: options.timezone, maxRows: options.maxRows, maxResultBytes: options.maxResultBytes },
    session: sessionSettings(config),
    allowCleartextPassword: options.allowCleartextPassword,
    scramCache,
    onCancelFailure,
  };
}
