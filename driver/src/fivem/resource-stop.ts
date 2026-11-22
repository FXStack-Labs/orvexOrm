// driver/src/fivem/resource-stop.ts
// onResourceStop is a local event: any server resource can raise it with TriggerEvent and any
// name. FXServer raises the real one with no invoking resource; a TriggerEvent from a script
// carries that script's name. (GetResourceState still answers "started" during the real event,
// FXServer 38435, so it cannot tell them apart.) Only the real event counts: the stop of
// orvexorm tears the driver down, the stop of a consumer rolls back its interactive sessions
// (ADR 0006). Synchronous: an async onResourceStop never completes (spike S1).

export type StoppableDriver = {
  shutdown(): void;
  releaseOwner(owner: string): void;
};

/** undefined when the native fails. */
function invokerOf(readInvoking: () => string | null): string | null | undefined {
  try {
    return readInvoking();
  } catch {
    return undefined;
  }
}

export function onResourceStop(
  driver: StoppableDriver,
  self: string,
  readInvoking: () => string | null,
): (resource: unknown) => void {
  return (resource) => {
    if (typeof resource !== "string") return;
    const invoker = invokerOf(readInvoking);
    const raisedByFxServer = invoker === null || invoker === "";
    if (resource === self) {
      // A failing native during our own stop: closing the sockets is the safe side.
      if (raisedByFxServer || invoker === undefined) driver.shutdown();
      return;
    }
    if (raisedByFxServer) driver.releaseOwner(resource);
  };
}
