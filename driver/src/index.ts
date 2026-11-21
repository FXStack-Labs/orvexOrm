// driver/src/index.ts
// Bundle entry: registers every export synchronously while the resource loads, so a
// consumer starting right after `ensure orvexorm` never sees "No such export".

import { registerExports } from "./exports";
import type { FiveMExports } from "./fivem/natives";

// Read through globalThis: a bare `exports` could be bound to a CommonJS module object.
const fivemExports = (globalThis as unknown as { exports: FiveMExports }).exports;

registerExports(fivemExports);
