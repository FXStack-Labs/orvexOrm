// driver/src/postgres/pool-connector.ts
// Opens the pooled PostgreSQL connections from the loaded configuration: CA file read once,
// one SCRAM salted-password cache for the configured password. The isolation level and the
// server-side limits travel in the startup options: no extra round trip per connection.

import type { DriverConfig } from "../config/load";
import { lazyRootCert } from "../transport/root-cert";
import type { ScramCache } from "./auth/scram-sha-256";
import { connectPostgres, type PostgresConnection } from "./connection";
import { postgresConnectParams } from "./params";

export function postgresOpener(
  config: DriverConfig,
  resourceDir: string,
  onCancelFailure?: (reason: string) => void,
): (signal?: AbortSignal) => Promise<PostgresConnection> {
  const ca = lazyRootCert(resourceDir, config.tls);
  const scramCache: ScramCache = new Map();
  return async (signal) =>
    connectPostgres(postgresConnectParams(config, await ca(), scramCache, onCancelFailure), signal);
}
