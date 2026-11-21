// driver/src/pool/types.ts
// What the pool needs from a connection, whatever the database.

import type { ConnectionState } from "../mysql/connection";

export interface PoolConnection {
  readonly state: ConnectionState;
  /** No socket or protocol failure so far. */
  readonly isOpen: boolean;
  /**
   * Inside a transaction or with autocommit off: the session must not reach another
   * caller (its writes would join that transaction), so the pool destroys it.
   */
  readonly holdsTransaction: boolean;
  ping(): Promise<void>;
  /** Resolves once no command runs: true if reusable, false if closed. */
  idle(): Promise<boolean>;
  /** Polite close (COM_QUIT) without waiting for the server. */
  close(): void;
  /** Immediate, synchronous teardown. */
  destroy(): void;
}

/** Opens one connection; the signal aborts the attempt (resource stop), destroying its socket at once. */
export type Connector<C extends PoolConnection> = (signal: AbortSignal) => Promise<C>;

export type Lease<C extends PoolConnection> = {
  readonly connection: C;
  /** Time spent waiting for the connection. */
  readonly waitMs: number;
};

export type PoolStats = {
  readonly size: number;
  readonly open: number;
  readonly idle: number;
  readonly busy: number;
  readonly opening: number;
  readonly waiting: number;
  readonly booted: boolean;
  readonly closed: boolean;
  readonly breaker: "closed" | "open";
  readonly consecutiveFailures: number;
};
