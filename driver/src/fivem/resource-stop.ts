// driver/src/fivem/resource-stop.ts
// onResourceStop is a local event: any server resource can raise it with TriggerEvent and any
// name. FXServer raises the real one with no invoking resource for a console stop, but under the
// name of the script that called StopResource or ExecuteCommand("stop ...") (FXServer 38435).
// GetResourceState still answers "started" while the event runs, so a stop raised by a script
// is decided later: real once the resource is no longer started (next tick), or once it starts
// again (a restart, whose onResourceStart comes in the same tick); a TriggerEvent leaves it
// started and changes nothing. The stop of orvexorm tears the driver down, the stop of a
// consumer rolls back its interactive sessions (ADR 0006). Synchronous: an async
// onResourceStop never completes (spike S1).

import type { OwnerStopMark } from "../session/sessions";

export type StoppableDriver = {
  shutdown(): void;
  releaseOwner(owner: string): void;
  /** Notes a stop not confirmed yet: what the owner opens from now on is not covered. */
  markOwnerStop(owner: string): OwnerStopMark;
  /** Rolls back what the owner had when the stop was marked. */
  releaseMarked(mark: OwnerStopMark): void;
};

export type StopNatives = {
  readInvoking: () => string | null;
  readState: (resource: string) => string;
  later: (ms: number, fn: () => void) => void;
};

/** Delays, from the stop event, at which a stop raised by a script is checked again. */
const STOP_CHECKS_MS = [0, 50, 250] as const;

/** undefined when the native fails. */
function readOrUndefined<T>(read: () => T): T | undefined {
  try {
    return read();
  } catch {
    return undefined;
  }
}

function stoppedState(state: string | undefined): boolean {
  return state !== undefined && state !== "started" && state !== "starting";
}

export function resourceStopHandlers(
  driver: StoppableDriver,
  self: string,
  natives: StopNatives,
): { onStop: (resource: unknown) => void; onStart: (resource: unknown) => void } {
  const suspects = new Map<string, OwnerStopMark>();

  const confirm = (resource: string, mark: OwnerStopMark): void => {
    if (suspects.get(resource) !== mark) return;
    suspects.delete(resource);
    driver.releaseMarked(mark);
  };

  const suspect = (resource: string): void => {
    const mark = driver.markOwnerStop(resource);
    suspects.set(resource, mark);
    for (const delay of STOP_CHECKS_MS) {
      natives.later(delay, () => {
        if (suspects.get(resource) !== mark) return;
        if (stoppedState(readOrUndefined(() => natives.readState(resource)))) confirm(resource, mark);
        else if (delay === STOP_CHECKS_MS[STOP_CHECKS_MS.length - 1]) suspects.delete(resource);
      });
    }
  };

  const onStop = (resource: unknown): void => {
    if (typeof resource !== "string") return;
    const invoker = readOrUndefined(natives.readInvoking);
    const raisedByFxServer = invoker === null || invoker === "";
    if (resource === self) {
      // A failing native during our own stop: closing the sockets is the safe side. A stop by a
      // script is left alone: FXServer closes the resource's sockets itself when it really stops.
      if (raisedByFxServer || invoker === undefined) driver.shutdown();
      return;
    }
    if (raisedByFxServer) {
      suspects.delete(resource);
      driver.releaseOwner(resource);
    } else if (invoker !== undefined) {
      suspect(resource);
    }
  };

  const onStart = (resource: unknown): void => {
    if (typeof resource !== "string") return;
    const mark = suspects.get(resource);
    if (mark !== undefined) confirm(resource, mark);
  };

  return { onStop, onStart };
}
