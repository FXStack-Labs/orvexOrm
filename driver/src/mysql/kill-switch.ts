// driver/src/mysql/kill-switch.ts
// Server-side cancellation of timed-out queries (plan §3.6): one side connection, opened on
// first need and reused, runs KILL QUERY ? (the id bound, never written into the SQL).
// Requests run one after the other; beyond maxPending the caller gets null and closes its
// connection instead. A KILL never rejects: the caller's grace period decides.

import type { BindValue } from "../fivem/params";
import { DriverError } from "../protocol/envelope";
import type { MysqlQueryResult, QueryCanceller, QueryOptions } from "./connection";

export type KillTarget = {
  query(sql: string, params?: readonly BindValue[], options?: QueryOptions): Promise<MysqlQueryResult>;
  destroy(): void;
};

export const DEFAULT_MAX_PENDING_KILLS = 8;
const KILL_SQL = "KILL QUERY ?";
const KILL_TIMEOUT_MS = 5000;
/** ER_NO_SUCH_THREAD: the query ended (and its connection maybe too) before the KILL. */
const UNKNOWN_THREAD = 1094;

function isUnknownThread(error: unknown): boolean {
  return error instanceof DriverError && error.details.dbCode === UNKNOWN_THREAD;
}

function isServerError(error: unknown): boolean {
  return error instanceof DriverError && error.details.dbCode !== undefined;
}

export class KillSwitch implements QueryCanceller {
  private target: KillTarget | null = null;
  private pending = 0;
  private queue: Promise<void> = Promise.resolve();

  constructor(
    private readonly open: () => Promise<KillTarget>,
    private readonly maxPending = DEFAULT_MAX_PENDING_KILLS,
  ) {}

  cancel(connectionId: number): Promise<void> | null {
    if (this.pending >= this.maxPending) return null;
    this.pending += 1;
    const run = this.queue
      .then(() => this.kill(connectionId))
      .finally(() => {
        this.pending -= 1;
      });
    this.queue = run;
    return run;
  }

  private async kill(connectionId: number): Promise<void> {
    const reused = this.target !== null;
    const target = await this.connection();
    if (target === null) return;
    const failed = await this.tryKill(target, connectionId);
    // A reused side connection may have been closed by the server while idle: one fresh try.
    if (failed && reused) {
      const fresh = await this.connection();
      if (fresh !== null) await this.tryKill(fresh, connectionId);
    }
  }

  /** True when the side connection failed (it is then dropped). */
  private async tryKill(target: KillTarget, connectionId: number): Promise<boolean> {
    try {
      await target.query(KILL_SQL, [connectionId], { timeoutMs: KILL_TIMEOUT_MS });
      return false;
    } catch (error) {
      if (isUnknownThread(error) || isServerError(error)) return false;
      this.drop(target);
      return true;
    }
  }

  private async connection(): Promise<KillTarget | null> {
    if (this.target !== null) return this.target;
    try {
      this.target = await this.open();
      return this.target;
    } catch {
      return null;
    }
  }

  private drop(target: KillTarget): void {
    target.destroy();
    if (this.target === target) this.target = null;
  }

  /** Synchronous teardown (resource stop). */
  close(): void {
    const target = this.target;
    this.target = null;
    target?.destroy();
  }
}
