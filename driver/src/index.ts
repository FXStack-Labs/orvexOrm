// driver/src/index.ts
// Bundle entry: reads the configuration once, then registers every export synchronously
// while the resource loads, so a consumer starting right after `ensure orvexorm` never
// sees "No such export". Then the warm-up connection starts (boot wait) and the resource
// stop is handled synchronously: an async onResourceStop never completes (spike S1).

import { loadDriverConfig, reportConfig } from "./config/load";
import { Driver } from "./driver";
import { registerExports } from "./exports";
import { readConvar } from "./fivem/convars";
import { consoleLogger } from "./fivem/log";
import type { FiveMExports } from "./fivem/natives";

// Read through globalThis: a bare `exports` could be bound to a CommonJS module object.
const fivemExports = (globalThis as unknown as { exports: FiveMExports }).exports;
const resourceName = GetCurrentResourceName();

// loadDriverConfig never throws, so registration below always runs.
const config = loadDriverConfig(readConvar);
const driver = new Driver(config, { logger: consoleLogger, resourceDir: GetResourcePath(resourceName) });

registerExports(fivemExports, driver);
reportConfig(config, consoleLogger);
driver.start();

// The stop of orvexorm tears everything down; the stop of a consumer rolls back its sessions.
on("onResourceStop", (resource: unknown) => {
  if (resource === resourceName) driver.shutdown();
  else if (typeof resource === "string") driver.releaseOwner(resource);
});
