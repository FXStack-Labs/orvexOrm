// driver/src/mysql/kill-switch.ts
// Server-side cancellation of timed-out queries (plan §3.6): one side connection, opened on
// first need and reused, runs KILL QUERY ? (the id bound, never written into the SQL).
// Requests run one after the other; beyond maxPending the caller gets null and closes its
// connection instead. A KILL never rejects: the caller's grace period decides. Every KILL
// that could not run is reported (the timed-out statement may still complete on the server).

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

/**
 * A refusal from a live server (no privilege...). CONNECTION_LOST can carry a dbCode too
 * (ERR 4031 before an idle connection is cut): that is a dead side connection, not a refusal.
 */
function isServerError(error: unknown): boolean {
  return error instanceof DriverError && error.details.dbCode !== undefined && error.code !== "CONNECTION_LOST";
}

/** Told why a KILL could not run: a reason naming no SQL, value or server message. */
export type CancelFailureReporter = (reason: string) => void;

function describeFailure(error: unknown): string {
  if (!(error instanceof DriverError)) return "unexpected error";
  return error.details.dbCode === undefined ? error.code : `${error.code} (server error ${error.details.dbCode})`;
}

export class KillSwitch implements QueryCanceller {
  private target: KillTarget | null = null;
  private pending = 0;
  private queue: Promise<void> = Promise.resolve();
  /** Set by close(): no side connection is opened or kept, queued KILLs do nothing, none is reported. */
  private closed = false;
  private readonly closing = new AbortController();

  constructor(
    private readonly open: (signal: AbortSignal) => Promise<KillTarget>,
    private readonly maxPending = DEFAULT_MAX_PENDING_KILLS,
    private readonly report: CancelFailureReporter = () => undefined,
  ) {}

  cancel(connectionId: number): Promise<void> | null {
    if (this.pending >= this.maxPending) {
      this.report("KILL queue full: the timed-out connection is closed instead");
      return null;
    }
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
    if (this.closed) return;
    const reused = this.target !== null;
    const target = await this.connection();
    if (target === null) return;
    const failure = await this.tryKill(target, connectionId);
    // close() destroyed the side connection under this KILL: a shutdown, not a failure.
    if (this.closed) return;
    // A reused side connection may have been closed by the server while idle: one fresh try.
    if (failure !== null && reused) {
      const fresh = await this.connection();
      if (fresh !== null) {
        const retried = await this.tryKill(fresh, connectionId);
        if (retried !== null && !this.closed) this.report(`KILL QUERY failed: ${retried}`);
      }
      return;
    }
    if (failure !== null) this.report(`KILL QUERY failed: ${failure}`);
  }

  /**
   * Null when the KILL ran (or the thread had already ended); else why it failed. A side
   * connection failure drops it; a server refusal (no privilege...) is reported at once.
   */
  private async tryKill(target: KillTarget, connectionId: number): Promise<string | null> {
    try {
      await target.query(KILL_SQL, [connectionId], { timeoutMs: KILL_TIMEOUT_MS });
      return null;
    } catch (error) {
      if (isUnknownThread(error)) return null;
      if (isServerError(error)) {
        this.report(`KILL QUERY refused: ${describeFailure(error)}`);
        return null;
      }
      this.drop(target);
      return describeFailure(error);
    }
  }

  private async connection(): Promise<KillTarget | null> {
    if (this.closed) return null;
    if (this.target !== null) return this.target;
    try {
      const target = await this.open(this.closing.signal);
      // Opened while close() ran: nothing may use it or keep it open.
      if (this.closed) {
        target.destroy();
        return null;
      }
      this.target = target;
      return target;
    } catch (error) {
      if (!this.closed) this.report(`the KILL side connection could not open: ${describeFailure(error)}`);
      return null;
    }
  }

  private drop(target: KillTarget): void {
    target.destroy();
    if (this.target === target) this.target = null;
  }

  /** Synchronous teardown (resource stop): also aborts an opening and empties the queue. */
  close(): void {
    this.closed = true;
    this.closing.abort();
    const target = this.target;
    this.target = null;
    target?.destroy();
  }
}
