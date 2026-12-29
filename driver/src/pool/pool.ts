// driver/src/pool/pool.ts
// Connection pool (plan §3.5): connections opened on demand and one at a time, up to `size`;
// a bounded FIFO queue (maxWaiting, then POOL_BUSY) with a deadline per request
// (acquireTimeoutMs, then POOL_TIMEOUT, pings included); a ping before reusing a connection idle for 30 s;
// eviction of long-idle connections. Until the first connection succeeds, requests wait up
// to bootWaitMs. The circuit breaker only guards the opening of new connections: requests
// still get the idle and busy ones, and fail fast only when no connection is alive.
// A connection given back inside a transaction is destroyed, never handed to another caller.
// close() is synchronous (resource stop): every timer is cleared, every socket destroyed,
// and a connection being opened is aborted.

import type { Logger } from "../fivem/log";
import { DriverError } from "../protocol/envelope";
import type { Breaker } from "./breaker";
import { type IdleEntry, isHealthy, partitionExpired } from "./health";
import type { Connector, Lease, PoolConnection, PoolStats } from "./types";
import { WaiterQueue } from "./waiters";

export type PoolSettings = {
  readonly size: number;
  readonly acquireTimeoutMs: number;
  readonly maxWaiting: number;
  readonly bootWaitMs: number;
  readonly idleCheckMs: number;
  readonly idleTimeoutMs: number;
  readonly sweepIntervalMs: number;
};

/** Health timings of plan §3.5; the other settings come from the configuration. */
export const POOL_TIMINGS = { idleCheckMs: 30_000, idleTimeoutMs: 600_000, sweepIntervalMs: 30_000 } as const;

const MS_PER_SECOND = 1000;
const UNEXPECTED_OPEN = "unexpected error while opening a pooled connection";

type Timer = ReturnType<typeof setTimeout>;

function toDriverError(error: unknown): DriverError {
  return error instanceof DriverError ? error : new DriverError("INTERNAL_ERROR", UNEXPECTED_OPEN, {}, error);
}

function unref(timer: Timer): Timer {
  (timer as { unref?: () => void }).unref?.();
  return timer;
}

function poolClosed(): DriverError {
  return new DriverError("POOL_CLOSED", "the orvexorm driver is stopping");
}

export class Pool<C extends PoolConnection> {
  private idleList: IdleEntry<C>[] = [];
  private readonly busy = new Set<C>();
  private readonly waiters = new WaiterQueue<C>();
  private opening = false;
  private booted = false;
  private closed = false;
  private bootLogged = false;
  private readonly bootDeadline: number;
  private retryTimer: Timer | undefined;
  private openAbort: AbortController | undefined;
  private sweepTimer: ReturnType<typeof setInterval> | undefined;

  constructor(
    private readonly open: Connector<C>,
    private readonly settings: PoolSettings,
    private readonly breaker: Breaker,
    private readonly logger: Logger,
    private readonly now: () => number = Date.now,
  ) {
    this.bootDeadline = now() + settings.bootWaitMs;
  }

  /** Opens the warm-up connection and starts the idle sweep. */
  start(): void {
    if (this.closed || this.sweepTimer !== undefined) return;
    this.sweepTimer = setInterval(() => this.sweep(), this.settings.sweepIntervalMs);
    (this.sweepTimer as { unref?: () => void }).unref?.();
    this.openNext(true);
  }

  get isBooted(): boolean {
    return this.booted;
  }

  async acquire(): Promise<Lease<C>> {
    const startedAt = this.now();
    if (this.closed) throw poolClosed();
    // No await unless an idle connection exists: the request must join the queue in the same
    // tick, before a connection released meanwhile could be parked as idle.
    let ready: C | null = null;
    while (ready === null && this.idleList.length > 0) ready = await this.takeIdle(startedAt);
    if (ready !== null) return { connection: ready, waitMs: this.now() - startedAt };
    this.assertUsable(this.now());
    if (this.waiters.length >= this.settings.maxWaiting) {
      // maxWaiting 0: no waiter ever asks for a connection, so the refused request does, or the
      // pool would never grow past the warm-up connection nor replace a lost one.
      if (this.waiters.length === 0) this.openNext(true);
      throw new DriverError(
        "POOL_BUSY",
        `too many requests are waiting for a database connection (${this.waiters.length} queued)`,
        { retryable: true },
      );
    }
    const timeoutMs = this.waitTimeout(startedAt);
    const pending = this.waiters.add(timeoutMs, () => this.timeoutError(timeoutMs));
    this.openNext(false);
    const connection = await pending;
    return { connection, waitMs: this.now() - startedAt };
  }

  /** Gives a connection back; a cancelling one stays busy until its cancellation ends. */
  release(connection: C): void {
    if (this.closed || !this.busy.has(connection)) {
      this.busy.delete(connection);
      if (this.closed) connection.destroy();
      return;
    }
    if (connection.state === "cancelling") {
      void connection.idle().then(() => this.release(connection));
      return;
    }
    this.busy.delete(connection);
    if (connection.state !== "idle" || !connection.isOpen || connection.holdsTransaction) {
      connection.destroy();
      this.openNext(false);
      return;
    }
    this.handOff(connection);
  }

  stats(): PoolStats {
    return {
      size: this.settings.size,
      open: this.idleList.length + this.busy.size,
      idle: this.idleList.length,
      busy: this.busy.size,
      opening: this.opening ? 1 : 0,
      waiting: this.waiters.length,
      booted: this.booted,
      closed: this.closed,
      breaker: this.breaker.state,
      consecutiveFailures: this.breaker.failures,
    };
  }

  /** Synchronous teardown: no await, every timer cleared, every socket destroyed. */
  close(): void {
    if (this.closed) return;
    this.closed = true;
    clearTimeout(this.retryTimer);
    clearInterval(this.sweepTimer);
    this.retryTimer = undefined;
    this.sweepTimer = undefined;
    this.openAbort?.abort(poolClosed());
    this.openAbort = undefined;
    this.waiters.rejectAll(poolClosed());
    const connections = [...this.idleList.map((entry) => entry.connection), ...this.busy];
    this.idleList = [];
    this.busy.clear();
    for (const connection of connections) {
      connection.close();
      connection.destroy();
    }
  }

  // ─── Acquisition ───

  /** Idle and busy connections: any of them may still serve a waiting request. */
  private live(): number {
    return this.idleList.length + this.busy.size;
  }

  /** Fails fast only when no connection is alive and the breaker forbids opening one. */
  private assertUsable(now: number): void {
    if (this.closed) throw poolClosed();
    if (this.live() > 0) return;
    const failFast = this.booted || this.breaker.permanent || now >= this.bootDeadline;
    if (failFast && this.breaker.blocked(now)) throw this.breaker.error(now);
  }

  /** Most recently used first: it is the most likely to still be alive. */
  private async takeIdle(startedAt: number): Promise<C | null> {
    for (let entry = this.idleList.pop(); entry !== undefined; entry = this.idleList.pop()) {
      const { connection } = entry;
      this.busy.add(connection);
      const health = await this.checkInTime(entry, this.acquireLeft(startedAt));
      if (health === true) return connection;
      this.busy.delete(connection);
      if (health === null) {
        connection.destroy();
        this.openNext(false);
        throw this.closed ? poolClosed() : this.timeoutError(this.settings.acquireTimeoutMs);
      }
    }
    return null;
  }

  /** isHealthy, or null once `leftMs` is over: a frozen server answers no ping. */
  private async checkInTime(entry: IdleEntry<C>, leftMs: number): Promise<boolean | null> {
    let timer: Timer | undefined;
    const expiry = new Promise<null>((resolve) => {
      timer = setTimeout(() => resolve(null), leftMs);
    });
    try {
      return await Promise.race([isHealthy(entry, this.now(), this.settings.idleCheckMs), expiry]);
    } finally {
      clearTimeout(timer);
    }
  }

  /** What is left of acquireTimeoutMs for a request made at `startedAt`. */
  private acquireLeft(startedAt: number): number {
    return Math.max(0, startedAt + this.settings.acquireTimeoutMs - this.now());
  }

  /** Before the first connection, a request waits until the end of the boot wait. */
  private waitTimeout(startedAt: number): number {
    const bootLeft = this.bootDeadline - startedAt;
    return !this.booted && bootLeft > 0 ? bootLeft : this.acquireLeft(startedAt);
  }

  /**
   * Before the first connection, the reason it fails says more than POOL_TIMEOUT. `waitedMs`:
   * what the request was granted (the rest of the boot wait, or acquireTimeoutMs after it).
   */
  private timeoutError(waitedMs: number): DriverError {
    if (!this.booted) {
      return (
        this.breaker.lastError ??
        new DriverError(
          "CONNECT_TIMEOUT",
          `the database did not answer within ${waitedMs} ms (no connection opened yet)`,
          { retryable: true },
        )
      );
    }
    return new DriverError(
      "POOL_TIMEOUT",
      `no database connection became free within ${this.settings.acquireTimeoutMs} ms ` +
        `(pool size ${this.settings.size}, ${this.waiters.length} still waiting)`,
      { retryable: true },
    );
  }

  private handOff(connection: C): void {
    this.busy.add(connection);
    if (this.waiters.serve(connection)) return;
    this.busy.delete(connection);
    this.idleList.push({ connection, since: this.now() });
  }

  // ─── Opening ───

  private total(): number {
    return this.live() + (this.opening ? 1 : 0);
  }

  private inBootWait(): boolean {
    return !this.booted && this.now() < this.bootDeadline;
  }

  /** One opening at a time; `warm` opens even when nobody waits (warm-up, boot retries). */
  private openNext(warm: boolean): void {
    if (this.closed || this.opening || this.total() >= this.settings.size) return;
    if (!warm && this.waiters.length === 0) return;
    const now = this.now();
    if (this.breaker.blocked(now)) {
      // The last live connection is gone: nothing can serve the waiters before the next attempt.
      if (this.live() === 0 && !this.inBootWait()) this.waiters.rejectAll(this.breaker.error(now));
      else this.scheduleRetry();
      return;
    }
    this.opening = true;
    const abort = new AbortController();
    this.openAbort = abort;
    this.open(abort.signal).then(
      (connection) => this.onOpened(connection),
      (error: unknown) => this.onOpenFailed(toDriverError(error)),
    );
  }

  private onOpened(connection: C): void {
    this.opening = false;
    this.openAbort = undefined;
    if (this.closed) {
      connection.destroy();
      return;
    }
    this.booted = true;
    this.breaker.recordSuccess();
    this.handOff(connection);
    this.openNext(false);
  }

  private onOpenFailed(error: DriverError): void {
    this.opening = false;
    this.openAbort = undefined;
    if (this.closed) return;
    const now = this.now();
    this.breaker.recordFailure(error, now);
    const permanent = this.breaker.permanent;
    if (!this.booted && !permanent) this.logBootWait(error);
    // Live connections serve the waiters once released, even after a permanent failure.
    if (this.live() === 0 && (permanent || !this.inBootWait())) this.waiters.rejectAll(error);
    if (!permanent && (this.inBootWait() || this.waiters.length > 0)) this.scheduleRetry();
  }

  private scheduleRetry(): void {
    if (this.retryTimer !== undefined || this.closed) return;
    const delay = Math.max(0, this.breaker.nextAttemptAt - this.now());
    this.retryTimer = unref(
      setTimeout(() => {
        this.retryTimer = undefined;
        this.openNext(this.inBootWait());
      }, delay),
    );
  }

  private logBootWait(error: DriverError): void {
    if (this.bootLogged) return;
    this.bootLogged = true;
    const seconds = Math.ceil(Math.max(0, this.bootDeadline - this.now()) / MS_PER_SECOND);
    this.logger.warn(`waiting for the database (${error.code}: ${error.message}); requests wait up to ${seconds} s`);
  }

  // ─── Idle sweep ───

  private sweep(): void {
    const { keep, expired } = partitionExpired(this.idleList, this.now(), this.settings.idleTimeoutMs);
    this.idleList = keep;
    for (const entry of expired) {
      entry.connection.close();
      entry.connection.destroy();
    }
  }
}
