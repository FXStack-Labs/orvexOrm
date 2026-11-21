// driver/src/fivem/bridge.ts
// Wraps export handlers so no throw or rejection ever crosses the Lua bridge (ADR 0010).

import { DriverError, type Envelope, type Failure, fail, ok } from "../protocol/envelope";

export type BridgeContext = {
  /** Resource that called the export, read synchronously at entry. */
  readonly owner: string;
};

export type BridgeHandler<A extends unknown[], T> = (context: BridgeContext, ...args: A) => T | Promise<T>;

export type BridgeExport<A extends unknown[], T> = (...args: A) => Envelope<T> | Promise<Envelope<T>>;

const UNEXPECTED_MESSAGE = "unexpected driver error";

// ─── Helpers ───

function currentOwner(): string {
  return GetInvokingResource() || GetCurrentResourceName();
}

/** Typed errors keep their code; anything else is hidden so no value leaks through the message. */
function toFailure(error: unknown): Failure {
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

async function settle<T>(pending: PromiseLike<T>, resource: string): Promise<Envelope<T>> {
  try {
    return ok(await pending);
  } catch (error) {
    return toFailure(error);
  } finally {
    scheduleTick(resource);
  }
}

// ─── Public API ───

export function wrap<A extends unknown[], T>(handler: BridgeHandler<A, T>): BridgeExport<A, T> {
  return (...args: A) => {
    try {
      const context: BridgeContext = { owner: currentOwner() };
      const result = handler(context, ...args);
      return isPromiseLike(result) ? settle(result, GetCurrentResourceName()) : ok(result);
    } catch (error) {
      return toFailure(error);
    }
  };
}
