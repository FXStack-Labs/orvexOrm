// driver/src/pool-pressure.ts
// Calls refused for want of a connection (POOL_TIMEOUT: the acquire deadline passed; POOL_BUSY:
// the waiter queue or the session slots were full) are counted per code and logged at most
// once per interval, naming the counts since the last line. stats() already counts them;
// this makes a sustained wait visible in the console. Codes and counts only, never SQL.

import type { Logger } from "./fivem/log";
import type { ErrorCode } from "./protocol/envelope";

const DEFAULT_WARN_INTERVAL_MS = 60_000;
const PRESSURE_CODES = ["POOL_TIMEOUT", "POOL_BUSY"] as const;
type PressureCode = (typeof PRESSURE_CODES)[number];

function isPressureCode(code: ErrorCode): code is PressureCode {
  return (PRESSURE_CODES as readonly string[]).includes(code);
}

const NO_REFUSAL: Readonly<Record<PressureCode, number>> = { POOL_TIMEOUT: 0, POOL_BUSY: 0 };

export class PoolPressure {
  private unreported: Readonly<Record<PressureCode, number>> = NO_REFUSAL;
  private lastWarnAt: number | null = null;

  constructor(
    private readonly logger: Logger,
    private readonly poolSize: number,
    private readonly now: () => number = () => performance.now(),
    private readonly warnIntervalMs = DEFAULT_WARN_INTERVAL_MS,
  ) {}

  /** One failed call; codes other than POOL_TIMEOUT and POOL_BUSY are ignored. */
  report(code: ErrorCode): void {
    if (!isPressureCode(code)) return;
    this.unreported = { ...this.unreported, [code]: this.unreported[code] + 1 };
    const at = this.now();
    if (this.lastWarnAt !== null && at - this.lastWarnAt < this.warnIntervalMs) return;
    this.lastWarnAt = at;
    const counts = PRESSURE_CODES.filter((name) => this.unreported[name] > 0)
      .map((name) => `${name} ${this.unreported[name]}`)
      .join(", ");
    this.unreported = NO_REFUSAL;
    this.logger.warn(
      `calls found no free database connection (${counts} since the last warning): ` +
        `look for slow queries or long transactions, then raise poolSize ${this.poolSize} ` +
        "if the database allows it (at most one warning a minute, all counted in stats().errors)",
    );
  }
}
