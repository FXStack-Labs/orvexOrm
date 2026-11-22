// driver/src/protocol/command-cycle.ts
// Life cycle of the one command a connection runs at a time, shared by the MySQL / MariaDB
// and PostgreSQL connections (plan J10, review J5): claim and release, the command deadline
// that closes a silent connection, the query timeout with server-side cancellation and its
// grace period, and interrupt(), which ends a timed query at once (session expiry, consumer
// resource stopped) through the same cancellation path.

import { DriverError } from "./envelope";

export type ConnectionState = "idle" | "busy" | "cancelling" | "closed";

export type CycleTransport = {
  /** No socket or protocol failure so far. */
  healthy(): boolean;
  /** Synchronous teardown of the socket (and of what depends on it). */
  teardown(): void;
};

/** How a timed query is stopped on the server once its wait ended. */
export type TimedQuery = {
  /** Called first, with the error the caller receives (MySQL stops the remaining commands). */
  readonly onExpire?: (error: DriverError) => void;
  /** Asks the server to stop the query; null when it cannot (the connection is then closed). */
  readonly requestCancel: () => Promise<unknown> | null;
};

export const DEFAULT_CANCEL_GRACE_MS = 5000;
const BUSY_MESSAGE = "the connection is already running a command";

export function queryTimeoutError(timeoutMs: number): DriverError {
  return new DriverError("QUERY_TIMEOUT", `query timed out after ${timeoutMs} ms`, { retryable: true });
}

function commandTimeoutError(timeoutMs: number): DriverError {
  return new DriverError("CONNECTION_LOST", `the database server did not answer within ${timeoutMs} ms`, {
    retryable: true,
  });
}

type Delay<T> = { readonly promise: Promise<T>; cancel(): void; fire(value: T): void };

function delay<T>(ms: number, value: T): Delay<T> {
  let timer: ReturnType<typeof setTimeout> | undefined;
  let settle: (value: T) => void = () => undefined;
  const promise = new Promise<T>((resolve) => {
    settle = resolve;
    timer = setTimeout(() => resolve(value), ms);
  });
  return {
    promise,
    cancel: () => clearTimeout(timer),
    fire: (early: T) => {
      clearTimeout(timer);
      settle(early);
    },
  };
}

/** Outcome of the wait of a timed query: in time, expired, or interrupted with an error. */
type WaitEnd = { readonly inTime: true } | { readonly inTime: false; readonly error: DriverError };

export class CommandCycle {
  private current: ConnectionState = "idle";
  private idleWaiters: Array<(reusable: boolean) => void> = [];
  private stopWait: ((error: DriverError) => void) | null = null;

  constructor(
    private readonly transport: CycleTransport,
    private readonly cancelGraceMs: number = DEFAULT_CANCEL_GRACE_MS,
  ) {}

  get state(): ConnectionState {
    return this.current;
  }

  /** Resolves once no command runs: true if the connection can be used again, false if closed. */
  idle(): Promise<boolean> {
    if (this.current === "idle") return Promise.resolve(true);
    if (this.current === "closed") return Promise.resolve(false);
    return new Promise((resolve) => this.idleWaiters.push(resolve));
  }

  claim(): void {
    if (this.current === "closed") {
      throw new DriverError("CONNECTION_LOST", "the database connection is closed", { retryable: true });
    }
    if (this.current !== "idle") throw new DriverError("INTERNAL_ERROR", BUSY_MESSAGE);
    this.current = "busy";
  }

  /** End of a command: idle again unless the transport failed meanwhile. */
  release(): void {
    if (this.current === "closed") return;
    if (!this.transport.healthy()) {
      this.markClosed();
      return;
    }
    this.current = "idle";
    this.settle(true);
  }

  markClosed(): void {
    this.current = "closed";
    this.transport.teardown();
    this.settle(false);
  }

  /** Polite close: the caller ends the socket itself (COM_QUIT, Terminate). */
  markClosedPolitely(): void {
    this.current = "closed";
    this.settle(false);
  }

  /**
   * Ends the wait of the running timed query now, with `error`, then cancels it on the
   * server as a timeout does. False when no timed query is waiting.
   */
  interrupt(error: DriverError): boolean {
    const stop = this.stopWait;
    if (stop === null) return false;
    stop(error);
    return true;
  }

  /**
   * Bounds one protocol command: when the server does not answer in time, `abort` gets a
   * retryable CONNECTION_LOST (the connection state is unknown) and the command fails with it.
   */
  async withDeadline<T>(command: Promise<T>, timeoutMs: number, abort: (error: DriverError) => void): Promise<T> {
    let timer: ReturnType<typeof setTimeout> | undefined;
    const deadline = new Promise<never>((_resolve, reject) => {
      timer = setTimeout(() => {
        const error = commandTimeoutError(timeoutMs);
        abort(error);
        reject(error);
      }, timeoutMs);
    });
    try {
      return await Promise.race([command, deadline]);
    } finally {
      clearTimeout(timer);
    }
  }

  /** Runs a claimed command without a time limit, then releases the connection. */
  async untimed<T>(work: Promise<T>): Promise<T> {
    try {
      return await work;
    } finally {
      this.release();
    }
  }

  /**
   * Waits for a claimed query at most timeoutMs. Past it (or on interrupt), the caller gets
   * QUERY_TIMEOUT (or the interrupt error) at once, while the connection stays "cancelling"
   * until the query has ended and the cancellation has run.
   */
  async timed<T>(work: Promise<T>, timeoutMs: number, query: TimedQuery): Promise<T> {
    const settled = work.then(
      () => true,
      () => true,
    );
    const end = await this.waitFor(settled, timeoutMs);
    if (end.inTime) {
      this.release();
      return work;
    }
    query.onExpire?.(end.error);
    this.current = "cancelling";
    void this.cancel(settled, query);
    throw end.error;
  }

  private async waitFor(settled: Promise<boolean>, timeoutMs: number): Promise<WaitEnd> {
    const expiry = delay<WaitEnd>(timeoutMs, { inTime: false, error: queryTimeoutError(timeoutMs) });
    this.stopWait = (error) => expiry.fire({ inTime: false, error });
    try {
      return await Promise.race([settled.then((): WaitEnd => ({ inTime: true })), expiry.promise]);
    } finally {
      this.stopWait = null;
      expiry.cancel();
    }
  }

  /**
   * After a timeout the connection stays out of use until the interrupted command has ended
   * and the cancellation has run (a late cancel would hit the next query), for the grace
   * period at most; then the socket is destroyed.
   */
  private async cancel(settled: Promise<boolean>, query: TimedQuery): Promise<void> {
    const cancelling = query.requestCancel();
    if (cancelling === null) {
      this.markClosed();
      return;
    }
    const finished = Promise.all([settled, cancelling.catch(() => undefined)]).then(() => true);
    const grace = delay(this.cancelGraceMs, false);
    const stopped = await Promise.race([finished, grace.promise]);
    grace.cancel();
    if (stopped) this.release();
    else this.markClosed();
  }

  private settle(reusable: boolean): void {
    const waiters = this.idleWaiters;
    this.idleWaiters = [];
    for (const resolve of waiters) resolve(reusable);
  }
}
