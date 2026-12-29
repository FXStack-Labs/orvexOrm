// driver/src/session/sessions.ts
// Interactive transactions (ADR 0006). A session pins one pooled connection inside a
// transaction until commit or rollback. Its owner is the resource that opened it; another
// resource gets SESSION_FOREIGN. One query at a time (SESSION_BUSY). After any error the
// session is aborted on every database: queries and commit answer TX_ABORTED, only rollback
// is accepted. A hard time limit interrupts the running query, rolls back and leaves a
// tombstone (SESSION_EXPIRED). Quotas: at most `perResource` sessions per resource and
// `total` (poolSize - 2) in all; a begin beyond waits for a slot, then POOL_TIMEOUT describes
// the caller's open sessions. A stopping consumer resource gets its sessions rolled back at once.

import { randomUUID } from "node:crypto";
import type { Logger } from "../fivem/log";
import { readParams } from "../fivem/params";
import type { QueryCanceller } from "../mysql/connection";
import type { Lease, PoolConnection } from "../pool/types";
import { DriverError } from "../protocol/envelope";
import type { DbQueryResult } from "../protocol/query-result";
import { readQueryOptions, readSql } from "../request";
import { altersSession, assertPoolSafe } from "../statement-guard";
import {
  abort,
  begin,
  commit,
  endedByFailure,
  startStatements,
  type TxConnection,
  type TxDialect,
} from "../transaction-steps";
import { readBeginOptions } from "./begin-options";
import { SlotQueue } from "./slots";
import { type EndReason, Tombstones } from "./tombstones";

export type SessionConnection = TxConnection &
  PoolConnection & {
    /** Ends the wait of the running query now (time limit, owner stopped). */
    interrupt?(error: DriverError): boolean;
  };

export type SessionLimits = {
  readonly total: number;
  readonly perResource: number;
  readonly acquireTimeoutMs: number;
  /** Begins one resource may have waiting for a slot. */
  readonly maxWaiting: number;
  readonly transactionTimeoutMs: number;
  /** 0: no per-query limit, the session time limit still applies. */
  readonly queryTimeoutMs: number;
};

export type SessionHost<C extends SessionConnection> = {
  readonly dialect: TxDialect;
  readonly limits: SessionLimits;
  readonly logger: Logger;
  readonly canceller?: QueryCanceller | undefined;
  readonly now?: () => number;
  acquire(): Promise<Lease<C>>;
  release(connection: C): void;
};

export type SessionStats = {
  open: number;
  pinned: number;
  waiting: number;
  byResource: Record<string, number>;
};

type Status = "open" | "busy" | "failed" | "closing";

/** What a consumer held when a script stopped it: the only sessions a confirmed stop ends. */
export type OwnerStopMark = { readonly owner: string; readonly generation: number };

/** The generation of a mark taken while the owner held nothing: its release ends nothing. */
export const NOTHING_HELD = -1;

type Session<C> = {
  readonly id: string;
  readonly owner: string;
  readonly connection: C;
  readonly startedAt: number;
  readonly deadline: number;
  /** The owner's generation when the begin started (see SessionRegistry.generations). */
  readonly generation: number;
  status: Status;
  /** A statement changed the connection's session: destroy it at the end. */
  discard: boolean;
  /** Set when the time limit or the owner's stop ended the session. */
  endedBy: EndReason | null;
  inflight: Promise<unknown> | null;
  /** The ROLLBACK under way (rollback, time limit, owner stopped): later callers await it. */
  closing: Promise<void> | null;
  timer: ReturnType<typeof setTimeout> | undefined;
};

/** Grace for ROLLBACK and COMMIT when queries have no time limit (orvex_query_timeout = 0). */
const STATEMENT_TIMEOUT_MS = 30_000;
/** COMMIT and ROLLBACK of a session get the time it has left plus this grace, at most. */
const END_GRACE_MS = 5_000;

const IN_SESSION =
  "transaction control and table locks (COMMIT, ROLLBACK, SAVEPOINT, LOCK TABLES...) are not allowed inside " +
  "an interactive session: end it with commit or rollback";

function sessionError(code: "SESSION_NOT_FOUND" | "SESSION_EXPIRED" | "SESSION_FOREIGN", reason?: EndReason) {
  if (code === "SESSION_FOREIGN") return new DriverError(code, "the session belongs to another resource");
  if (code === "SESSION_NOT_FOUND") {
    return new DriverError(code, reason === "closed" ? "the session already ended" : "no session has this id");
  }
  return new DriverError(
    code,
    reason === "ownerStopped"
      ? "the resource that opened the session stopped: the transaction was rolled back"
      : "the session exceeded its time limit: the transaction was rolled back",
  );
}

const busy = () =>
  new DriverError("SESSION_BUSY", "the session is already running a call: run its queries one after the other");
const aborted = () =>
  new DriverError("TX_ABORTED", "the transaction is aborted after an error; only rollback is accepted");

const rolledBackMeanwhile = () =>
  new DriverError("TX_ABORTED", "the session was rolled back while this query was running");

function implicitCommit(): DriverError {
  return new DriverError(
    "COMMIT_UNKNOWN",
    "the statement ended the transaction of the session (implicit commit, as DDL does on MySQL and MariaDB): " +
      "what ran before it is written and cannot be rolled back; only rollback is accepted now",
    { retryable: false },
  );
}

function unexpected(error: unknown): DriverError {
  return error instanceof DriverError
    ? error
    : new DriverError("INTERNAL_ERROR", "unexpected session error", {}, error);
}

export class SessionRegistry<C extends SessionConnection> {
  private readonly active = new Map<string, Session<C>>();
  private readonly tombstones: Tombstones;
  private readonly slots: SlotQueue;
  private readonly now: () => number;
  /**
   * Per owner, bumped at each stop (confirmed or only marked): a session and a begin carry the
   * generation they started in. Generations up to `stoppedUpTo` belong to stopped instances: a
   * begin still opening in one of them is undone.
   */
  private readonly generations = new Map<string, number>();
  private readonly stoppedUpTo = new Map<string, number>();
  /** Begins still opening, by owner (a mark must cover them). */
  private readonly opening = new Map<string, number>();
  /** Connections taken from the pool and not given back yet (sessions, begins, rollbacks). */
  private readonly pinned = new Set<C>();
  private closed = false;

  constructor(private readonly host: SessionHost<C>) {
    this.now = host.now ?? Date.now;
    this.tombstones = new Tombstones(this.now);
    this.slots = new SlotQueue(host.limits, (owner) => this.describeOwn(owner));
  }

  // ─── Exports ───

  async begin(owner: string, rawOptions: unknown): Promise<{ sessionId: string }> {
    this.assertOpen();
    const options = readBeginOptions(rawOptions, this.host.limits.transactionTimeoutMs);
    const generation = this.generations.get(owner) ?? 0;
    this.opening.set(owner, (this.opening.get(owner) ?? 0) + 1);
    try {
      return await this.open(owner, generation, options);
    } finally {
      const left = (this.opening.get(owner) ?? 1) - 1;
      if (left > 0) this.opening.set(owner, left);
      else this.opening.delete(owner);
    }
  }

  private async open(
    owner: string,
    generation: number,
    options: ReturnType<typeof readBeginOptions>,
  ): Promise<{ sessionId: string }> {
    await this.slots.reserve(owner, generation);
    let lease: Lease<C>;
    try {
      lease = await this.host.acquire();
    } catch (error) {
      this.slots.free(owner);
      throw unexpected(error);
    }
    const { connection } = lease;
    this.pinned.add(connection);
    try {
      await begin(connection, this.statementOptions(), startStatements(this.host.dialect, options));
    } catch (error) {
      this.giveBack(connection, owner, false);
      throw unexpected(error);
    }
    if (this.closed || this.isDead(owner, generation)) {
      await abort(connection, this.statementOptions());
      this.giveBack(connection, owner, false);
      throw this.closed ? closedError() : sessionError("SESSION_EXPIRED", "ownerStopped");
    }
    return { sessionId: this.register(owner, connection, options.timeoutMs, generation).id };
  }

  async query(
    owner: string,
    id: string,
    rawSql: unknown,
    rawParams: unknown,
    rawCount: unknown,
    rawOptions: unknown,
  ): Promise<DbQueryResult> {
    const session = this.lookup(owner, id);
    if (session.status === "busy" || session.status === "closing") throw busy();
    if (session.status === "failed") throw aborted();
    session.status = "busy";
    const work = this.run(session, rawSql, rawParams, rawCount, rawOptions);
    session.inflight = work;
    // Only a query still "busy" moves the session on: "closing" (a rollback or the time limit
    // interrupted it) is final.
    try {
      const result = await work;
      // DDL, LOCK TABLES… commit implicitly on MySQL / MariaDB: the statements before it
      // are written and the next ones would run in autocommit, out of any rollback. A DDL
      // that fails has committed too: run() checks that case (endedByFailure).
      if (session.status === "busy" && !session.connection.holdsTransaction) {
        session.status = "failed";
        throw implicitCommit();
      }
      if (session.status === "busy") session.status = "open";
      return result;
    } catch (error) {
      if (session.endedBy !== null) throw sessionError("SESSION_EXPIRED", session.endedBy);
      if (session.status === "busy") session.status = "failed";
      throw unexpected(error);
    } finally {
      session.inflight = null;
    }
  }

  async commit(owner: string, id: string): Promise<Record<string, never>> {
    const session = this.lookup(owner, id);
    if (session.status === "busy" || session.status === "closing") throw busy();
    if (session.status === "failed") throw aborted();
    session.status = "closing";
    try {
      await commit(session.connection, this.statementOptions(session));
    } finally {
      this.end(session, "closed");
    }
    return {};
  }

  async rollback(owner: string, id: string): Promise<{ alreadyClosed: boolean }> {
    const session = this.active.get(id);
    if (session === undefined) {
      const tombstone = this.tombstones.get(id);
      if (tombstone === undefined) throw sessionError("SESSION_NOT_FOUND");
      if (tombstone.owner !== owner) throw sessionError("SESSION_FOREIGN");
      return { alreadyClosed: true };
    }
    if (session.owner !== owner) throw sessionError("SESSION_FOREIGN");
    if (session.closing !== null) {
      await session.closing;
      return { alreadyClosed: true };
    }
    if (session.status === "closing") throw busy(); // COMMIT under way
    session.status = "closing";
    session.closing = this.rollBack(session).then(() => this.end(session, "closed"));
    await session.closing;
    return { alreadyClosed: false };
  }

  /** A consumer resource stopped: its sessions are rolled back now (started synchronously). */
  releaseOwner(owner: string): void {
    this.releaseUpTo(owner, this.nextGeneration(owner));
    this.slots.dropOwner(owner);
  }

  /**
   * A stop raised by a script, not confirmed yet (it may be a TriggerEvent): nothing ends now.
   * Sessions and begins started from now on are outside the mark, so a confirmed stop followed
   * by a restart never rolls back what the new instance opened.
   */
  markOwnerStop(owner: string): OwnerStopMark {
    // A TriggerEvent can name any resource: one that holds nothing leaves no state behind.
    if (!this.holdsAnything(owner)) return { owner, generation: NOTHING_HELD };
    return { owner, generation: this.nextGeneration(owner) };
  }

  /** The marked stop is confirmed: what the owner had at the mark is rolled back. */
  releaseMarked(mark: OwnerStopMark): void {
    if (mark.generation === NOTHING_HELD) return;
    this.releaseUpTo(mark.owner, mark.generation);
    this.slots.dropOwner(mark.owner, mark.generation);
  }

  /** orvexorm stops: synchronous, every pinned socket destroyed (the server rolls back). */
  closeAll(): void {
    this.closed = true;
    this.slots.close(closedError());
    for (const session of this.active.values()) {
      clearTimeout(session.timer);
      session.connection.destroy();
      this.host.release(session.connection);
    }
    this.active.clear();
    this.pinned.clear();
    this.tombstones.clear();
  }

  stats(): SessionStats {
    const byResource: Record<string, number> = {};
    for (const session of this.active.values()) byResource[session.owner] = (byResource[session.owner] ?? 0) + 1;
    return { open: this.active.size, pinned: this.pinned.size, waiting: this.slots.waiting, byResource };
  }

  // ─── Helpers ───

  private assertOpen(): void {
    if (this.closed) throw closedError();
  }

  /** With a session, COMMIT and ROLLBACK never outlive its time limit by more than END_GRACE_MS. */
  private statementOptions(session?: Session<C>) {
    const { queryTimeoutMs } = this.host.limits;
    const base = queryTimeoutMs > 0 ? queryTimeoutMs : STATEMENT_TIMEOUT_MS;
    const left = session === undefined ? base : Math.max(0, Math.floor(session.deadline - performance.now()));
    return { timeoutMs: Math.min(base, left + END_GRACE_MS), canceller: this.host.canceller };
  }

  /** Bumps the owner's generation; returns the one that just ended. */
  private nextGeneration(owner: string): number {
    const current = this.generations.get(owner) ?? 0;
    this.generations.set(owner, current + 1);
    return current;
  }

  private holdsAnything(owner: string): boolean {
    if (this.opening.has(owner)) return true;
    for (const session of this.active.values()) if (session.owner === owner) return true;
    return false;
  }

  private isDead(owner: string, generation: number): boolean {
    return generation <= (this.stoppedUpTo.get(owner) ?? -1);
  }

  private releaseUpTo(owner: string, generation: number): void {
    this.stoppedUpTo.set(owner, Math.max(generation, this.stoppedUpTo.get(owner) ?? -1));
    for (const session of [...this.active.values()]) {
      if (session.owner === owner && session.generation <= generation) this.terminate(session, "ownerStopped");
    }
  }

  private register(owner: string, connection: C, timeoutMs: number, generation: number): Session<C> {
    const startedAt = this.now();
    const session: Session<C> = {
      id: randomUUID(),
      owner,
      connection,
      startedAt,
      deadline: performance.now() + timeoutMs,
      generation,
      status: "open",
      discard: false,
      endedBy: null,
      inflight: null,
      closing: null,
      timer: undefined,
    };
    const timer = setTimeout(() => this.terminate(session, "expired"), timeoutMs);
    (timer as { unref?: () => void }).unref?.();
    session.timer = timer;
    this.active.set(session.id, session);
    return session;
  }

  private lookup(owner: string, id: unknown): Session<C> {
    const key = typeof id === "string" ? id : "";
    const session = this.active.get(key);
    if (session !== undefined) {
      if (session.owner !== owner) throw sessionError("SESSION_FOREIGN");
      return session;
    }
    const tombstone = this.tombstones.get(key);
    if (tombstone === undefined) throw sessionError("SESSION_NOT_FOUND");
    if (tombstone.owner !== owner) throw sessionError("SESSION_FOREIGN");
    if (tombstone.reason === "closed") throw sessionError("SESSION_NOT_FOUND", "closed");
    throw sessionError("SESSION_EXPIRED", tombstone.reason);
  }

  private async run(
    session: Session<C>,
    rawSql: unknown,
    rawParams: unknown,
    rawCount: unknown,
    rawOptions: unknown,
  ): Promise<DbQueryResult> {
    const sql = readSql(rawSql);
    try {
      assertPoolSafe(sql);
    } catch {
      throw new DriverError("STATEMENT_UNSUPPORTED", IN_SESSION);
    }
    const params = readParams(rawParams, typeof rawCount === "number" ? rawCount : Number.NaN);
    const options = readQueryOptions(rawOptions, this.host.limits.queryTimeoutMs);
    if (altersSession(sql)) session.discard = true;
    const left = Math.floor(session.deadline - performance.now());
    if (left <= 0) throw sessionError("SESSION_EXPIRED", "expired");
    try {
      return await session.connection.query(sql, params, {
        timeoutMs: options.timeoutMs > 0 ? Math.min(options.timeoutMs, left) : left,
        columns: options.columns,
        insertIdColumn: options.insertIdColumn,
        canceller: this.host.canceller,
      });
    } catch (error) {
      throw await this.failureOf(session, sql, error);
    }
  }

  /**
   * The error of a failed session query; COMMIT_UNKNOWN when it had ended the transaction
   * (MySQL / MariaDB DDL). Probed inside the query's work, so a rollback or the time limit
   * waits for the probe. A session no longer "busy" is being rolled back: never probed.
   */
  private async failureOf(session: Session<C>, sql: string, error: unknown): Promise<unknown> {
    if (!(error instanceof DriverError) || session.status !== "busy") return error;
    const ended = await endedByFailure(
      session.connection,
      sql,
      error,
      this.host.dialect,
      this.statementOptions(session),
    );
    return ended ? implicitCommit() : error;
  }

  /** Time limit or owner stopped: tombstone now, interrupt the running query, then roll back. */
  private terminate(session: Session<C>, reason: EndReason): void {
    if (this.active.get(session.id) !== session || session.status === "closing") return;
    session.endedBy = reason;
    const running = session.inflight;
    session.status = "closing";
    if (running !== null) session.connection.interrupt?.(sessionError("SESSION_EXPIRED", reason));
    this.forget(session, reason);
    session.closing = (async () => {
      if (running !== null) await running.catch(() => undefined);
      await this.rollBack(session);
      this.giveBack(session.connection, session.owner, session.discard);
    })();
  }

  /** A query still running is interrupted; a connection being cancelled is awaited (grace bounded). */
  private async rollBack(session: Session<C>): Promise<void> {
    const { connection } = session;
    if (session.inflight !== null) connection.interrupt?.(rolledBackMeanwhile());
    if (connection.state === "cancelling" || connection.state === "busy") await connection.idle();
    await abort(connection, this.statementOptions(session));
  }

  /** Ends a session whose connection is idle (or destroyed): it goes back to the pool. */
  private end(session: Session<C>, reason: EndReason): void {
    if (this.active.get(session.id) !== session) return;
    this.forget(session, reason);
    this.giveBack(session.connection, session.owner, session.discard);
  }

  private forget(session: Session<C>, reason: EndReason): void {
    clearTimeout(session.timer);
    this.active.delete(session.id);
    this.tombstones.add(session.id, session.owner, reason);
  }

  private giveBack(connection: C, owner: string, discard: boolean): void {
    if (discard) connection.destroy();
    this.pinned.delete(connection);
    this.host.release(connection);
    this.slots.free(owner);
  }

  /** The caller's own open sessions and their ages, for its POOL_TIMEOUT. */
  private describeOwn(owner: string): string {
    const now = this.now();
    const ages = [...this.active.values()]
      .filter((session) => session.owner === owner)
      .map((session) => Math.round((now - session.startedAt) / 1000));
    return ages.length === 0 ? "none" : `${owner}: ${ages.length} (open for ${ages.join(", ")} s)`;
  }
}

function closedError(): DriverError {
  return new DriverError("POOL_CLOSED", "the orvexorm driver is stopping");
}
