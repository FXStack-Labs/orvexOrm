// driver/src/mysql/params.ts
// Connection parameters of one MySQL / MariaDB connection, from the loaded configuration.

import type { DriverConfig } from "../config/load";
import { DriverError } from "../protocol/envelope";
import type { MysqlConnectParams } from "./connect";

export function mysqlConnectParams(config: DriverConfig, ca: Buffer | undefined): MysqlConnectParams {
  const { connection } = config;
  if (connection.dialect !== "mysql") {
    throw new DriverError("INTERNAL_ERROR", "MySQL connection parameters asked for another dialect");
  }
  return {
    endpoint: connection.endpoint,
    user: connection.user,
    password: connection.password,
    database: connection.database,
    tls: config.tls,
    ca,
    connectTimeoutMs: config.options.connectTimeoutMs,
    results: {
      timezone: config.options.timezone,
      maxRows: config.options.maxRows,
      maxResultBytes: config.options.maxResultBytes,
    },
  };
}
