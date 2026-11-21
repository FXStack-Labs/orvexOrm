// driver/src/mysql/pool-connector.ts
// Opens the pooled MySQL / MariaDB connections from the loaded configuration: CA file read
// once, then each connection gets the configured isolation level (plan §3.2).

import type { DriverConfig } from "../config/load";
import type { IsolationLevel } from "../config/settings";
import { DriverError } from "../protocol/envelope";
import { loadRootCert } from "../transport/root-cert";
import { connectMysql, type MysqlConnection } from "./connection";
import { mysqlConnectParams } from "./params";

/** Closed list: the level is written into the SQL, so it never comes from free text. */
const ISOLATION_SQL: Readonly<Record<IsolationLevel, string>> = {
  "READ UNCOMMITTED": "SET SESSION TRANSACTION ISOLATION LEVEL READ UNCOMMITTED",
  "READ COMMITTED": "SET SESSION TRANSACTION ISOLATION LEVEL READ COMMITTED",
  "REPEATABLE READ": "SET SESSION TRANSACTION ISOLATION LEVEL REPEATABLE READ",
  SERIALIZABLE: "SET SESSION TRANSACTION ISOLATION LEVEL SERIALIZABLE",
};

export type MysqlOpeners = {
  /** A pooled connection, isolation level applied; the signal aborts the attempt. */
  readonly pooled: (signal?: AbortSignal) => Promise<MysqlConnection>;
  /** A plain connection (the KILL QUERY side connection). */
  readonly plain: (signal?: AbortSignal) => Promise<MysqlConnection>;
};

export function mysqlOpeners(config: DriverConfig, resourceDir: string): MysqlOpeners {
  let ca: Promise<Buffer | undefined> | null = null;
  const rootCert = config.tls.mode === "none" ? null : config.tls.rootCert;

  const plain = async (signal?: AbortSignal): Promise<MysqlConnection> => {
    // A failed read is retried on the next attempt (the file may be fixed meanwhile).
    ca ??= loadRootCert(resourceDir, rootCert).catch((error: unknown) => {
      ca = null;
      throw error;
    });
    return connectMysql(mysqlConnectParams(config, await ca), signal);
  };

  const pooled = async (signal?: AbortSignal): Promise<MysqlConnection> => {
    const connection = await plain(signal);
    const stop = () => connection.destroy();
    signal?.addEventListener("abort", stop, { once: true });
    try {
      await connection.query(ISOLATION_SQL[config.settings.isolationLevel]);
    } catch (error) {
      connection.destroy();
      throw error instanceof DriverError
        ? error
        : new DriverError("INTERNAL_ERROR", "unexpected error while preparing a connection");
    } finally {
      signal?.removeEventListener("abort", stop);
    }
    return connection;
  };

  return { pooled, plain };
}
