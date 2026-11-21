// driver/src/exports.ts
// Bridge exports of the orvexorm resource (plan §2.4). J0 ships ping and info only.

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

function ping(): PingResult {
  return { latencyMs: 0 };
}

function info(): DriverInfo {
  return { version: DRIVER_VERSION, dialect: null, flavor: null, serverVersion: null, ready: false, tls: null };
}

const HANDLERS: Readonly<Record<ExportName, BridgeExport<[], unknown>>> = {
  ping: wrap(ping),
  info: wrap(info),
};

// ─── Registration ───

export function registerExports(register: FiveMExports): void {
  for (const name of EXPORT_NAMES) {
    register(name, HANDLERS[name] as ExportHandler);
  }
}
