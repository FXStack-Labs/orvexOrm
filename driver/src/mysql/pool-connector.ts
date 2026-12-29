// driver/src/mysql/pool-connector.ts
// Opens the pooled MySQL / MariaDB connections from the loaded configuration: CA file read
// once, then each connection gets the configured isolation level (plan §3.2), within the
// opening deadline, and adds its statement cache lookups to the driver's counters.

import type { DriverConfig } from "../config/load";
import type { IsolationLevel } from "../config/settings";
import { lazyRootCert } from "../transport/root-cert";
import { connectMysql, type MysqlConnection } from "./connection";
import { mysqlConnectParams } from "./params";
import type { StatementCounters } from "./statements";

/** Closed list: the level is written into the SQL, so it never comes from free text. */
const ISOLATION_SQL: Readonly<Record<IsolationLevel, string>> = {
  "READ UNCOMMITTED": "SET SESSION TRANSACTION ISOLATION LEVEL READ UNCOMMITTED",
  "READ COMMITTED": "SET SESSION TRANSACTION ISOLATION LEVEL READ COMMITTED",
  "REPEATABLE READ": "SET SESSION TRANSACTION ISOLATION LEVEL REPEATABLE READ",
  SERIALIZABLE: "SET SESSION TRANSACTION ISOLATION LEVEL SERIALIZABLE",
};

/**
 * A server started with autocommit = 0 (or an init_connect that sets it) would report a pooled
 * write as done, then roll it back with its connection. Always sent: MySQL does not show the
 * mode in the status flags of the statements before the first write.
 */
const AUTOCOMMIT_ON = "SET autocommit = 1";

export type MysqlOpeners = {
  /** A pooled connection, isolation level applied and autocommit on; the signal aborts the attempt. */
  readonly pooled: (signal?: AbortSignal) => Promise<MysqlConnection>;
  /** A plain connection (the KILL QUERY side connection). */
  readonly plain: (signal?: AbortSignal) => Promise<MysqlConnection>;
};

export function mysqlOpeners(config: DriverConfig, resourceDir: string, counters?: StatementCounters): MysqlOpeners {
  const ca = lazyRootCert(resourceDir, config.tls);

  const plain = async (signal?: AbortSignal): Promise<MysqlConnection> =>
    connectMysql(mysqlConnectParams(config, await ca()), signal);

  // The SET runs inside connectMysql: a server that stops answering after authentication
  // ends in CONNECT_TIMEOUT, the connection destroyed, instead of holding the pool's opening.
  const pooled = async (signal?: AbortSignal): Promise<MysqlConnection> =>
    connectMysql(
      {
        ...mysqlConnectParams(config, await ca()),
        statementCounters: counters,
        setupSql: [ISOLATION_SQL[config.settings.isolationLevel], AUTOCOMMIT_ON],
      },
      signal,
    );

  return { pooled, plain };
}
