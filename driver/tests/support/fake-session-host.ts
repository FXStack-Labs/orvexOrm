// driver/tests/support/fake-session-host.ts
// In-memory pinned connections and pool for the interactive session unit tests.

import type { BindValue } from "../../src/fivem/params";
import type { ConnectionState, MysqlQueryResult, QueryOptions } from "../../src/mysql/connection";
import { DriverError } from "../../src/protocol/envelope";
import type { SessionConnection, SessionHost } from "../../src/session/sessions";
import { OK_RESULT, silentLogger } from "./fake-pool-connection";

export type Sent = { sql: string; params: readonly BindValue[]; options: QueryOptions };

/** A connection whose queries answer through `answer`; `hold` keeps the next query pending. */
export class FakeSessionConnection implements SessionConnection {
  current: ConnectionState = "idle";
  holdsTransaction = false;
  lastResultBytes = 0;
  destroyed = false;
  readonly sent: Sent[] = [];
  answer: (sql: string) => MysqlQueryResult | DriverError = () => OK_RESULT;
  hold = false;
  private pending: { resolve: () => void; reject: (error: DriverError) => void } | null = null;

  constructor(readonly id: number) {}

  get state(): ConnectionState {
    return this.current;
  }

  get isOpen(): boolean {
    return this.current !== "closed";
  }

  async query(sql: string, params: readonly BindValue[] = [], options: QueryOptions = {}): Promise<MysqlQueryResult> {
    if (this.current !== "idle") throw new DriverError("INTERNAL_ERROR", "busy");
    this.sent.push({ sql, params, options });
    this.current = "busy";
    if (this.hold) {
      this.hold = false;
      await new Promise<void>((resolve, reject) => {
        this.pending = { resolve, reject };
      });
    }
    this.current = "idle";
    const answer = this.answer(sql);
    if (answer instanceof DriverError) throw answer;
    if (sql.startsWith("START TRANSACTION")) this.holdsTransaction = true;
    if (sql === "COMMIT" || sql === "ROLLBACK") this.holdsTransaction = false;
    return answer;
  }

  /** Lets the held query answer. */
  finish(): void {
    const pending = this.pending;
    this.pending = null;
    pending?.resolve();
  }

  interrupt(error: DriverError): boolean {
    const pending = this.pending;
    if (pending === null) return false;
    this.pending = null;
    this.current = "idle";
    pending.reject(error);
    return true;
  }

  ping(): Promise<void> {
    return Promise.resolve();
  }

  idle(): Promise<boolean> {
    return Promise.resolve(this.current !== "closed");
  }

  close(): void {
    this.current = "closed";
  }

  destroy(): void {
    this.destroyed = true;
    this.current = "closed";
  }

  sql(): string[] {
    return this.sent.map((entry) => entry.sql);
  }
}

export type FakeHost = SessionHost<FakeSessionConnection> & {
  readonly created: FakeSessionConnection[];
  readonly released: FakeSessionConnection[];
  /** Busy connections (acquired, not released). */
  busy(): number;
  clock: number;
};

export function fakeHost(overrides: Partial<SessionHost<FakeSessionConnection>> = {}): FakeHost {
  const created: FakeSessionConnection[] = [];
  const released: FakeSessionConnection[] = [];
  let busy = 0;
  const host: FakeHost = {
    created,
    released,
    busy: () => busy,
    clock: 0,
    dialect: "mysql",
    logger: silentLogger,
    limits: {
      total: 8,
      perResource: 2,
      acquireTimeoutMs: 50,
      maxWaiting: 1000,
      transactionTimeoutMs: 30_000,
      queryTimeoutMs: 60_000,
    },
    now: () => host.clock,
    async acquire() {
      busy += 1;
      const connection = new FakeSessionConnection(created.length + 1);
      created.push(connection);
      return { connection, waitMs: 0 };
    },
    release(connection) {
      busy -= 1;
      released.push(connection);
    },
    ...overrides,
  };
  return host;
}

export async function failure(promise: Promise<unknown>): Promise<DriverError> {
  try {
    await promise;
  } catch (error) {
    return error as DriverError;
  }
  throw new Error("expected a failure");
}
