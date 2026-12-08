// driver/src/fivem/bridge.ts
// Wraps export handlers so no throw or rejection ever crosses the Lua bridge (ADR 0010).
// The answer of a caller that is stopping or stopped is dropped: FXServer would call its
// function reference, which is gone, and log "Error in nested ref call" (seen in J10, a
// consumer stopped during an interactive session query). The dropped promise never settles,
// so FXServer keeps that call's state: stats().bridge.droppedAnswers counts them.
// An unexpected exception (a driver bug) reaches Lua as a generic INTERNAL_ERROR; the console
// gets its type and stack frames, never its message (Node puts values there), once a minute.

import { DriverError, type Envelope, type Failure, fail, ok } from "../protocol/envelope";
import { consoleLogger, type Logger } from "./log";

export type BridgeContext = {
  /** Resource that called the export, read synchronously at entry. */
  readonly owner: string;
};

export type BridgeHandler<A extends unknown[], T> = (context: BridgeContext, ...args: A) => T | Promise<T>;

export type BridgeExport<A extends unknown[], T> = (...args: A) => Envelope<T> | Promise<Envelope<T>>;

const UNEXPECTED_MESSAGE = "unexpected driver error";
/** At most one console line per period: a bug hit in a loop must not flood the console. */
const UNEXPECTED_LOG_INTERVAL_MS = 60_000;
const STACK_FRAME = /^\s+at /;

export type UnexpectedReporter = (error: unknown) => void;

// ─── Helpers ───

/**
 * The type and the "at …" lines of the original exception: no line of its message. The stack
 * opens with "Name: message", one line per message line, skipped first: a message line may
 * itself look like a frame.
 */
function describeUnexpected(error: unknown): string {
  const original = error instanceof DriverError && error.cause !== undefined ? error.cause : error;
  if (!(original instanceof Error)) return `${UNEXPECTED_MESSAGE} (a thrown ${typeof original})`;
  const headerLines = 1 + (original.message.match(/\n/g)?.length ?? 0);
  const frames = (original.stack ?? "")
    .split("\n")
    .slice(headerLines)
    .filter((line) => STACK_FRAME.test(line));
  return [`${UNEXPECTED_MESSAGE} (${original.name})`, ...frames].join("\n");
}

/** Logs an unexpected error, at most once per UNEXPECTED_LOG_INTERVAL_MS. */
export function unexpectedReporter(logger: Logger, now: () => number = () => performance.now()): UnexpectedReporter {
  let loggedAt: number | null = null;
  return (error) => {
    const at = now();
    if (loggedAt !== null && at - loggedAt < UNEXPECTED_LOG_INTERVAL_MS) return;
    loggedAt = at;
    logger.error(describeUnexpected(error));
  };
}

const reportToConsole = unexpectedReporter(consoleLogger);

function isUnexpected(error: unknown): boolean {
  return !(error instanceof DriverError) || error.code === "INTERNAL_ERROR";
}

function currentOwner(): string {
  return GetInvokingResource() || GetCurrentResourceName();
}

/** Typed errors keep their code; anything else is hidden so no value leaks through the message. */
function toFailure(error: unknown, report: UnexpectedReporter): Failure {
  if (isUnexpected(error)) report(error);
  if (error instanceof DriverError) return error.toEnvelope();
  return fail("INTERNAL_ERROR", UNEXPECTED_MESSAGE);
}

function isPromiseLike<T>(value: T | PromiseLike<T>): value is PromiseLike<T> {
  return typeof (value as { then?: unknown } | null)?.then === "function";
}

/** Best effort: a failing native (resource stopping, older runtime) must not replace the envelope. */
function scheduleTick(resource: string): void {
  try {
    ScheduleResourceTick(resource);
  } catch {
    // The envelope still reaches Lua on the next natural tick.
  }
}

// Only a stop proves the caller's reference is going away; any other state ("uninitialized",
// "missing"...) proves nothing, so that caller gets its answer.
const GONE_STATES: ReadonlySet<string> = new Set(["stopping", "stopped"]);

let dropCount = 0;

/** Answers dropped because their caller had stopped, since the driver loaded. */
export function droppedAnswers(): number {
  return dropCount;
}

/** Best effort: when the native fails, the caller is taken as still there. */
function callerGone(owner: string): boolean {
  try {
    return GONE_STATES.has(GetResourceState(owner));
  } catch {
    return false;
  }
}

/** A promise that never settles: nothing will ever call the gone caller's reference. */
function dropped<T>(): Promise<T> {
  return new Promise<T>(() => undefined);
}

async function settle<T>(
  pending: PromiseLike<T>,
  resource: string,
  owner: string,
  report: UnexpectedReporter,
): Promise<Envelope<T>> {
  let envelope: Envelope<T>;
  try {
    envelope = ok(await pending);
  } catch (error) {
    envelope = toFailure(error, report);
  }
  scheduleTick(resource);
  if (callerGone(owner)) {
    dropCount += 1;
    return dropped();
  }
  return envelope;
}

// ─── Public API ───

/** `report`: where an unexpected error goes (the console by default; tests pass their own). */
export function wrap<A extends unknown[], T>(
  handler: BridgeHandler<A, T>,
  report: UnexpectedReporter = reportToConsole,
): BridgeExport<A, T> {
  return (...args: A) => {
    try {
      const context: BridgeContext = { owner: currentOwner() };
      const result = handler(context, ...args);
      return isPromiseLike(result) ? settle(result, GetCurrentResourceName(), context.owner, report) : ok(result);
    } catch (error) {
      return toFailure(error, report);
    }
  };
}
