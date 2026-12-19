// driver/src/fivem/status-command.ts
// Console command `orvexorm` (A-19): `orvexorm status` prints info() and stats() in a few
// lines for an incident (txAdmin console included): the game (gta5 or rdr3) on the first
// one, and the 10 resources that spent the most time on the database; `orvexorm reset` clears the latency peaks, the recent window and that
// time by resource. Server console only (source 0). It prints what info() and
// stats() expose and nothing else: never the host, the user, the password, the database,
// any SQL text or param. ExecuteCommand from another server resource also runs with source 0,
// so the console cannot be told apart from it: `reset` names the invoking resource in its
// line, so a reset the operator did not make shows in the log (G2 review). `orvexorm debug`
// shows and edits the convar orvex_debug, and names the invoking resource the same way.

import type { Driver, DriverInfo } from "../driver";
import { type Latency, RECENT_WINDOW_MS, type ResourceLatency } from "../observe";
import { type DebugConvar, fivemDebugConvar, runDebugCommand } from "./debug-convar";

export const STATUS_COMMAND = "orvexorm";
const CONSOLE_SOURCE = 0;
const USAGE = "usage: orvexorm status | orvexorm reset | orvexorm debug [add <resource> | remove <resource> | clear]";

export type CommandHandler = (source: number, args: readonly string[]) => void;

function latencyLine(kind: string, latency: Latency): string {
  const { recent } = latency;
  return (
    `  latency ${kind}: ${latency.count} calls, max ${latency.maxMs} ms, peak ${latency.peakMs} ms; ` +
    `last ${recent.windowMs / 1000} s: ${recent.count} calls, p50 ${recent.p50Ms} ms, ` +
    `p95 ${recent.p95Ms} ms, p99 ${recent.p99Ms} ms, max ${recent.maxMs} ms`
  );
}

/** Resources listed by `orvexorm status`, the most database time first. */
const TOP_RESOURCES = 10;

function resourceLines(byResource: Readonly<Record<string, ResourceLatency>>): string[] {
  const entries = Object.entries(byResource);
  if (entries.length === 0) return ["  database time by resource: none"];
  // Most time first; on a tie (calls under a millisecond), most calls first.
  const top = [...entries].sort(([, a], [, b]) => b.totalMs - a.totalMs || b.count - a.count).slice(0, TOP_RESOURCES);
  return [
    `  database time by resource (top ${top.length} of ${entries.length}):`,
    ...top.map(
      ([owner, latency]) =>
        `    ${owner}: ${latency.count} calls, total ${latency.totalMs} ms, max ${latency.maxMs} ms, ` +
        `p95 last ${RECENT_WINDOW_MS / 1000} s ${latency.recentP95Ms} ms`,
    ),
  ];
}

type Scalar = number | string | boolean;

/** "a=1, b=2", or "none". */
function pairs(record: Readonly<Record<string, Scalar>>): string {
  const entries = Object.entries(record);
  return entries.length === 0 ? "none" : entries.map(([key, value]) => `${key}=${value}`).join(", ");
}

const SCALAR_TYPES: ReadonlySet<string> = new Set(["number", "string", "boolean"]);

/** Scalar fields only (pool state, counters): nested objects are printed on their own lines. */
function scalars(record: object): Record<string, Scalar> {
  return Object.fromEntries(Object.entries(record).filter(([, value]) => SCALAR_TYPES.has(typeof value)));
}

/** "mysql mariadb 11.4.4-MariaDB", without the parts not known yet. */
function database(info: DriverInfo): string {
  return [info.dialect ?? "no dialect", info.flavor, info.serverVersion].filter((part) => part !== null).join(" ");
}

function statusLines(driver: Driver): string[] {
  const info = driver.info();
  const stats = driver.stats();
  const pool = stats.pool;
  const { sessions, counters } = stats;
  return [
    `version ${info.version}, ${database(info)}, game ${info.game}`,
    `  ready ${info.ready}, tls ${info.tls ?? "unknown"}`,
    pool === null ? "  pool: none" : `  pool: ${pairs(scalars(pool))}`,
    `  sessions: open ${sessions.open}, pinned ${sessions.pinned}, waiting ${sessions.waiting}`,
    `  counters: ${pairs(scalars(counters))}`,
    `  errors: ${pairs(stats.errors)}`,
    `  largeResults: ${pairs(stats.largeResults)}`,
    `  calls by resource: ${pairs(stats.resources)}`,
    ...Object.entries(stats.latency).map(([kind, latency]) => latencyLine(kind, latency)),
    ...resourceLines(stats.resourceLatency),
    stats.statements === null ? "  statements: n/a" : `  statements: ${pairs(scalars(stats.statements))}`,
  ];
}

/** "by resource x" or "from the console": who ran reset or a debug change. */
function commandOrigin(invoker: string | null): string {
  return invoker === null || invoker === "" ? "from the console" : `by resource ${invoker}`;
}

export function statusCommand(
  driver: Driver,
  print: (line: string) => void,
  invokingResource: () => string | null = () => null,
  debugConvar: DebugConvar = fivemDebugConvar,
): CommandHandler {
  return (source, args) => {
    if (source !== CONSOLE_SOURCE) return;
    const sub = args[0] ?? "status";
    if (sub === "status") {
      for (const line of statusLines(driver)) print(line);
      return;
    }
    if (sub === "reset") {
      driver.resetPeaks();
      print(`latency peaks, recent window and database time by resource reset (${commandOrigin(invokingResource())})`);
      return;
    }
    if (sub === "debug") {
      runDebugCommand(debugConvar, args.slice(1), print, () => commandOrigin(invokingResource()));
      return;
    }
    print(USAGE);
  };
}
