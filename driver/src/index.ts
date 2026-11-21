// driver/src/index.ts
// Bundle entry: reads the configuration once, then registers every export synchronously
// while the resource loads, so a consumer starting right after `ensure orvexorm` never
// sees "No such export". A configuration problem is logged once here and answered by
// the exports that need the database.

import { loadDriverConfig, reportConfig } from "./config/load";
import { registerExports } from "./exports";
import { readConvar } from "./fivem/convars";
import { consoleLogger } from "./fivem/log";
import type { FiveMExports } from "./fivem/natives";

// Read through globalThis: a bare `exports` could be bound to a CommonJS module object.
const fivemExports = (globalThis as unknown as { exports: FiveMExports }).exports;

// loadDriverConfig never throws, so registration below always runs.
const config = loadDriverConfig(readConvar);

registerExports(fivemExports, config);
reportConfig(config, consoleLogger);
