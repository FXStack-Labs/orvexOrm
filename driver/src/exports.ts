// driver/src/exports.ts
// Bridge exports of the orvexorm resource (plan §2.4). Each handler is wrapped: the owner is
// read synchronously at entry and the result is always an envelope (ADR 0010).

import type { Driver } from "./driver";
import { type BridgeExport, droppedAnswers, wrap } from "./fivem/bridge";
import type { ExportHandler, FiveMExports } from "./fivem/natives";
import { secureRandomHex } from "./fivem/random";

/** Single source for the export names, also used by the Node version guard of the bundle. */
export const EXPORT_NAMES = [
  "query",
  "batch",
  "begin",
  "sessionQuery",
  "commit",
  "rollback",
  "info",
  "stats",
  "ping",
  "randomBytes",
  "queryLog",
] as const;

export type ExportName = (typeof EXPORT_NAMES)[number];

// biome-ignore lint/suspicious/noExplicitAny: handlers take different bridge arguments.
type AnyExport = BridgeExport<any[], unknown>;

function buildHandlers(driver: Driver): Readonly<Record<ExportName, AnyExport>> {
  return {
    query: wrap((context, sql: unknown, params: unknown, count: unknown, options: unknown) =>
      driver.query(context.owner, sql, params, count, options),
    ),
    batch: wrap((context, queries: unknown, options: unknown) => driver.batch(context.owner, queries, options)),
    begin: wrap((context, options: unknown) => driver.begin(context.owner, options)),
    sessionQuery: wrap((context, sessionId: unknown, sql: unknown, params: unknown, count: unknown, options: unknown) =>
      driver.sessionQuery(context.owner, sessionId, sql, params, count, options),
    ),
    commit: wrap((context, sessionId: unknown) => driver.commit(context.owner, sessionId)),
    rollback: wrap((context, sessionId: unknown) => driver.rollback(context.owner, sessionId)),
    info: wrap(() => driver.info()),
    stats: wrap(() => ({ ...driver.stats(), bridge: { droppedAnswers: droppedAnswers() } })),
    ping: wrap(() => driver.ping()),
    randomBytes: wrap((_context, count: unknown) => secureRandomHex(count)),
    queryLog: wrap((context, command: unknown, lifetimeMs: unknown) =>
      driver.queryLog(context.owner, command, lifetimeMs),
    ),
  };
}

export function registerExports(register: FiveMExports, driver: Driver): void {
  const handlers = buildHandlers(driver);
  for (const name of EXPORT_NAMES) {
    register(name, handlers[name] as ExportHandler);
  }
}
