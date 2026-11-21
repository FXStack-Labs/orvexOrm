// driver/src/exports.ts
// Bridge exports of the orvexorm resource (plan §2.4). J0/J1 ship ping and info only.

import type { ConfigResult } from "./config/load";
import { type BridgeExport, wrap } from "./fivem/bridge";
import type { ExportHandler, FiveMExports } from "./fivem/natives";
import { DRIVER_VERSION } from "./version";

/** Single source for the export names, also used by the Node version guard of the bundle. */
export const EXPORT_NAMES = ["ping", "info"] as const;

export type ExportName = (typeof EXPORT_NAMES)[number];

export type PingResult = { latencyMs: number };

export type DriverInfo = {
  version: string;
  dialect: "mysql" | "postgres" | null;
  flavor: "mysql" | "mariadb" | "postgres" | null;
  serverVersion: string | null;
  ready: boolean;
  tls: boolean | null;
};

// ─── Handlers ───

/** Bridge liveness only until the pool exists (J4); it does not touch the database yet. */
function ping(): PingResult {
  return { latencyMs: 0 };
}

/** The dialect comes from the connection string scheme; nothing about the host or the credentials. */
function info(config: ConfigResult): DriverInfo {
  const dialect = config.ok ? config.config.connection.dialect : null;
  return { version: DRIVER_VERSION, dialect, flavor: null, serverVersion: null, ready: false, tls: null };
}

function buildHandlers(config: ConfigResult): Readonly<Record<ExportName, BridgeExport<[], unknown>>> {
  return {
    ping: wrap(ping),
    info: wrap(() => info(config)),
  };
}

// ─── Registration ───

export function registerExports(register: FiveMExports, config: ConfigResult): void {
  const handlers = buildHandlers(config);
  for (const name of EXPORT_NAMES) {
    register(name, handlers[name] as ExportHandler);
  }
}
