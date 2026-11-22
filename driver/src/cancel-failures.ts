// driver/src/cancel-failures.ts
// A timed-out query whose server-side cancellation failed (KILL QUERY refused, side
// connection or CancelRequest unreachable) may still complete on the server: such failures
// are counted for the stats export and logged, at most once per interval. The reasons
// name error codes only, never SQL, values or server messages.

import type { Logger } from "./fivem/log";

const DEFAULT_WARN_INTERVAL_MS = 60_000;

export class CancelFailures {
  private total = 0;
  private lastWarnAt: number | null = null;

  constructor(
    private readonly logger: Logger,
    private readonly now: () => number = () => performance.now(),
    private readonly warnIntervalMs = DEFAULT_WARN_INTERVAL_MS,
  ) {}

  get count(): number {
    return this.total;
  }

  report(reason: string): void {
    this.total += 1;
    const at = this.now();
    if (this.lastWarnAt !== null && at - this.lastWarnAt < this.warnIntervalMs) return;
    this.lastWarnAt = at;
    this.logger.warn(
      `a timed-out query could not be cancelled on the server (${reason}): it may still complete, ` +
        `so its outcome is unknown; ${this.total} so far`,
    );
  }
}
