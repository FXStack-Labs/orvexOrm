// driver/tests/support/fake-pool-connection.ts
// In-memory connection and connector for pool and driver unit tests.

import type { ConnectionState, MysqlQueryResult, QueryOptions } from "../../src/mysql/connection";
import type { PoolConnection } from "../../src/pool/types";
import { DriverError } from "../../src/protocol/envelope";

export class FakeConnection implements PoolConnection {
  current: ConnectionState = "idle";
  open = true;
  pings = 0;
  failPing = false;
  /** The ping never answers (frozen server). */
  hangPing = false;
  closed = false;
  destroyed = false;
  holdsTransaction = false;
  private waiters: Array<(reusable: boolean) => void> = [];

  constructor(readonly id: number) {}

  get state(): ConnectionState {
    return this.current;
  }

  get isOpen(): boolean {
    return this.open && this.current !== "closed";
  }

  async ping(): Promise<void> {
    this.pings += 1;
    if (this.hangPing) await new Promise<never>(() => undefined);
    if (this.failPing) {
      this.current = "closed";
      throw new DriverError("CONNECTION_LOST", "gone", { retryable: true });
    }
  }

  idle(): Promise<boolean> {
    if (this.current === "idle") return Promise.resolve(true);
    if (this.current === "closed") return Promise.resolve(false);
    return new Promise((resolve) => this.waiters.push(resolve));
  }

  /** Ends a "cancelling" state, as the end of a KILL QUERY would. */
  finishCancel(reusable: boolean): void {
    this.current = reusable ? "idle" : "closed";
    for (const resolve of this.waiters.splice(0)) resolve(reusable);
  }

  close(): void {
    this.closed = true;
    this.current = "closed";
  }

  destroy(): void {
    this.destroyed = true;
    this.current = "closed";
  }
}

export type FakeConnector = {
  readonly open: (signal: AbortSignal) => Promise<FakeConnection>;
  readonly created: FakeConnection[];
  /** The abort signal of every attempt, in order. */
  readonly signals: AbortSignal[];
  attempts: number;
  /** Errors thrown by the next attempts, in order; then attempts succeed. */
  readonly failures: DriverError[];
  /** While set, attempts wait for release() before answering. */
  hold: boolean;
  release(): void;
};

export function fakeConnector(): FakeConnector {
  let pending: Array<() => void> = [];
  const connector: FakeConnector = {
    created: [],
    signals: [],
    attempts: 0,
    failures: [],
    hold: false,
    release() {
      const waiting = pending;
      pending = [];
      for (const resume of waiting) resume();
    },
    async open(signal: AbortSignal) {
      connector.attempts += 1;
      connector.signals.push(signal);
      if (connector.hold) await new Promise<void>((resume) => pending.push(resume));
      const failure = connector.failures.shift();
      if (failure !== undefined) throw failure;
      const connection = new FakeConnection(connector.created.length + 1);
      connector.created.push(connection);
      return connection;
    },
  };
  return connector;
}

export function sleep(ms: number): Promise<void> {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

export const silentLogger = { warn: () => undefined, error: () => undefined };

// ─── Driver-level fake ───

export type QueryHandler = (sql: string, params: readonly unknown[]) => MysqlQueryResult | Promise<MysqlQueryResult>;

export const OK_RESULT: MysqlQueryResult = { rows: [], affectedRows: 0, changedRows: 0, insertId: null, warnings: 0 };

/** A pooled connection that answers queries through a handler shared by the whole connector. */
export class FakeDriverConnection extends FakeConnection {
  readonly flavor = "mariadb" as const;
  readonly serverVersion = "11.4.4-MariaDB";
  readonly tls = false;
  readonly sent: string[] = [];
  readonly options: QueryOptions[] = [];
  lastResultBytes = 0;

  constructor(
    id: number,
    private readonly handler: () => QueryHandler,
  ) {
    super(id);
  }

  async query(sql: string, params: readonly unknown[] = [], options: QueryOptions = {}): Promise<MysqlQueryResult> {
    this.sent.push(sql);
    this.options.push(options);
    const result = await this.handler()(sql, params);
    if (sql === "START TRANSACTION") this.holdsTransaction = true;
    if (sql === "COMMIT" || sql === "ROLLBACK") this.holdsTransaction = false;
    return result;
  }
}

export type FakeDriverConnector = {
  readonly open: () => Promise<FakeDriverConnection>;
  readonly created: FakeDriverConnection[];
  readonly failures: DriverError[];
  handler: QueryHandler;
};

export function fakeDriverConnector(): FakeDriverConnector {
  const connector: FakeDriverConnector = {
    created: [],
    failures: [],
    handler: () => OK_RESULT,
    async open() {
      const failure = connector.failures.shift();
      if (failure !== undefined) throw failure;
      const connection = new FakeDriverConnection(connector.created.length + 1, () => connector.handler);
      connector.created.push(connection);
      return connection;
    },
  };
  return connector;
}
