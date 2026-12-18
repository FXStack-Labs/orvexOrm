// driver/src/fivem/server-shutdown.ts
// txAdmin raises txAdmin:events:serverShuttingDown from its resource `monitor`, with `delay`:
// the milliseconds before it kills the process. It is a local event: any server resource can
// raise it with TriggerEvent, so only the one from `monitor` counts. The driver only logs the
// work still in flight: it refuses nothing (resources save on this very event) and closes
// nothing (onResourceStop does, if it comes). The ORM side is ORM.onShutdown (core/shutdown.lua).

export const SERVER_SHUTTING_DOWN_EVENT = "txAdmin:events:serverShuttingDown";

const TXADMIN_RESOURCE = "monitor";

export type ShutdownStatsSource = {
  stats(): { pool: { busy: number; waiting: number } | null; sessions: { open: number } };
};

function raisedByTxAdmin(readInvoking: () => string | null): boolean {
  try {
    return readInvoking() === TXADMIN_RESOURCE;
  } catch {
    return false;
  }
}

function announcedDelay(payload: unknown): number | null {
  if (typeof payload !== "object" || payload === null) return null;
  const delay = (payload as { delay?: unknown }).delay;
  return typeof delay === "number" && Number.isFinite(delay) && delay >= 0 ? delay : null;
}

export function onServerShuttingDown(
  driver: ShutdownStatsSource,
  log: (line: string) => void,
  readInvoking: () => string | null,
): (payload: unknown) => void {
  return (payload) => {
    if (!raisedByTxAdmin(readInvoking)) return;
    const delay = announcedDelay(payload);
    const { pool, sessions } = driver.stats();
    const when = delay === null ? "" : ` in ${delay} ms`;
    log(
      `txAdmin announced the server shutdown${when} (connections in use: ${pool?.busy ?? 0}, ` +
        `waiting for a connection: ${pool?.waiting ?? 0}, interactive transactions open: ${sessions.open})`,
    );
  };
}
