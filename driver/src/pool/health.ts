// driver/src/pool/health.ts
// Health of idle connections: a connection idle for longer than idleCheckMs is pinged before
// it is handed out (the server may have closed it meanwhile, wait_timeout); one idle for
// longer than idleTimeoutMs is closed by the periodic sweep.

import type { PoolConnection } from "./types";

export type IdleEntry<C extends PoolConnection> = {
  readonly connection: C;
  /** When it went back to the pool. */
  readonly since: number;
};

/** True when the connection may be handed out; a failed one is destroyed. */
export async function isHealthy<C extends PoolConnection>(
  entry: IdleEntry<C>,
  now: number,
  idleCheckMs: number,
): Promise<boolean> {
  const { connection } = entry;
  if (connection.state !== "idle" || !connection.isOpen) {
    connection.destroy();
    return false;
  }
  if (now - entry.since < idleCheckMs) return true;
  try {
    await connection.ping();
    return connection.state === "idle" && connection.isOpen;
  } catch {
    connection.destroy();
    return false;
  }
}

/** Splits the idle list into the entries to keep and those idle for too long. */
export function partitionExpired<C extends PoolConnection>(
  entries: readonly IdleEntry<C>[],
  now: number,
  idleTimeoutMs: number,
): { keep: IdleEntry<C>[]; expired: IdleEntry<C>[] } {
  const keep: IdleEntry<C>[] = [];
  const expired: IdleEntry<C>[] = [];
  for (const entry of entries) (now - entry.since >= idleTimeoutMs ? expired : keep).push(entry);
  return { keep, expired };
}
