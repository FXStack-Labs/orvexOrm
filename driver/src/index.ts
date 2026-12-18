// driver/src/index.ts
// Bundle entry: reads the configuration once, then registers every export synchronously
// while the resource loads, so a consumer starting right after `ensure orvexorm` never
// sees "No such export". Then the warm-up connection starts (boot wait) and the resource
// stop is handled synchronously: an async onResourceStop never completes (spike S1). The
// console command `orvexorm` prints info() and stats() for an incident, and the txAdmin shutdown
// announcement is logged with the work still in flight.

import { loadDriverConfig, reportConfig } from "./config/load";
import { Driver } from "./driver";
import { registerExports } from "./exports";
import { readConvar, readGameName } from "./fivem/convars";
import { consoleLogger } from "./fivem/log";
import type { FiveMExports } from "./fivem/natives";
import { onResourceStop } from "./fivem/resource-stop";
import { onServerShuttingDown, SERVER_SHUTTING_DOWN_EVENT } from "./fivem/server-shutdown";
import { STATUS_COMMAND, statusCommand } from "./fivem/status-command";

// Read through globalThis: a bare `exports` could be bound to a CommonJS module object.
const fivemExports = (globalThis as unknown as { exports: FiveMExports }).exports;
const resourceName = GetCurrentResourceName();

// loadDriverConfig never throws, so registration below always runs.
const config = loadDriverConfig(readConvar);
const driver = new Driver(config, {
  logger: consoleLogger,
  resourceDir: GetResourcePath(resourceName),
  game: readGameName(),
  resource: resourceName,
});

registerExports(fivemExports, driver);
reportConfig(config, consoleLogger);
driver.start();

// `orvexorm status` / `orvexorm reset` from the server console (A-19); restricted, and the
// handler itself ignores any source but the console.
RegisterCommand(
  STATUS_COMMAND,
  statusCommand(
    driver,
    (line) => consoleLogger.warn(line),
    () => GetInvokingResource(),
  ),
  true,
);

// The stop of orvexorm tears everything down; the stop of a consumer rolls back its sessions.
// Only the event FXServer raises itself counts: any resource can raise it with TriggerEvent.
on(
  "onResourceStop",
  onResourceStop(driver, resourceName, () => GetInvokingResource()),
);

// txAdmin announces the shutdown before it kills the process: one line with the work still in
// flight. Nothing is refused nor closed (resources save on this event); only `monitor` counts.
on(
  SERVER_SHUTTING_DOWN_EVENT,
  onServerShuttingDown(
    driver,
    (line) => consoleLogger.warn(line),
    () => GetInvokingResource(),
  ),
);
