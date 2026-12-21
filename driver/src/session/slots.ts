// driver/src/session/slots.ts
// Session quotas (ADR 0006): at most `perResource` sessions per resource and `total` in all,
// counted from the moment a begin is accepted. A begin beyond them waits in FIFO order for a
// slot, up to acquireTimeoutMs, then fails with POOL_TIMEOUT describing the caller's own
// sessions. A waiter blocked by its own resource's quota never holds back another resource,
// and a resource has at most `maxWaiting` begins waiting (beyond, POOL_BUSY).

import { POOL_RESERVE } from "../config/options";
import { DriverError } from "../protocol/envelope";

export type SlotLimits = {
  readonly total: number;
  readonly perResource: number;
  readonly acquireTimeoutMs: number;
  /** Begins one resource may have waiting; beyond, POOL_BUSY at once. */
  readonly maxWaiting: number;
};

type Waiter = {
  readonly owner: string;
  /** The owner's generation when the begin started (SessionRegistry). */
  readonly generation: number;
  readonly grant: () => void;
  readonly fail: (error: DriverError) => void;
};

export class SlotQueue {
  private readonly held = new Map<string, number>();
  private count = 0;
  private queue: Waiter[] = [];
  private closedWith: DriverError | null = null;

  constructor(
    private readonly limits: SlotLimits,
    private readonly describeOwn: (owner: string) => string,
  ) {}

  get waiting(): number {
    return this.queue.length;
  }

  /** Resolves once `owner` holds a slot; free() gives it back. */
  reserve(owner: string, generation = 0): Promise<void> {
    if (this.closedWith !== null) return Promise.reject(this.closedWith);
    if (this.limits.total <= 0) {
      return Promise.reject(
        new DriverError(
          "POOL_BUSY",
          `interactive transactions need a pool of at least ${POOL_RESERVE + 1} connections ` +
            `(poolSize - ${POOL_RESERVE} sessions at most): raise poolSize`,
        ),
      );
    }
    // serve() runs after every change, so no queued waiter fits now: a fitting begin is
    // granted at once without overtaking anybody.
    if (this.fits(owner)) {
      this.take(owner);
      return Promise.resolve();
    }
    if (this.waitingOf(owner) >= this.limits.maxWaiting) {
      return Promise.reject(
        new DriverError(
          "POOL_BUSY",
          `resource ${owner} already has ${this.limits.maxWaiting} interactive transactions waiting for a slot`,
          { retryable: true },
        ),
      );
    }
    return new Promise((resolve, reject) => {
      const timer = setTimeout(() => {
        this.queue = this.queue.filter((entry) => entry !== waiter);
        reject(this.quotaError(owner));
      }, this.limits.acquireTimeoutMs);
      (timer as { unref?: () => void }).unref?.();
      const waiter: Waiter = {
        owner,
        generation,
        grant: () => {
          clearTimeout(timer);
          resolve();
        },
        fail: (error) => {
          clearTimeout(timer);
          reject(error);
        },
      };
      this.queue.push(waiter);
    });
  }

  free(owner: string): void {
    const held = this.held.get(owner) ?? 0;
    if (held <= 0) return;
    if (held === 1) this.held.delete(owner);
    else this.held.set(owner, held - 1);
    this.count -= 1;
    this.serve();
  }

  /** The owner stopped: its waiting begins (up to a generation, all by default) fail at once. */
  dropOwner(owner: string, upToGeneration = Number.POSITIVE_INFINITY): void {
    const stopped = (entry: Waiter) => entry.owner === owner && entry.generation <= upToGeneration;
    const dropped = this.queue.filter(stopped);
    this.queue = this.queue.filter((entry) => !stopped(entry));
    for (const waiter of dropped) {
      waiter.fail(new DriverError("SESSION_EXPIRED", "the resource that asked for the session stopped"));
    }
    this.serve();
  }

  close(error: DriverError): void {
    this.closedWith = error;
    const waiting = this.queue;
    this.queue = [];
    for (const waiter of waiting) waiter.fail(error);
  }

  private waitingOf(owner: string): number {
    return this.queue.reduce((sum, entry) => sum + (entry.owner === owner ? 1 : 0), 0);
  }

  private fits(owner: string): boolean {
    return this.count < this.limits.total && (this.held.get(owner) ?? 0) < this.limits.perResource;
  }

  private take(owner: string): void {
    this.held.set(owner, (this.held.get(owner) ?? 0) + 1);
    this.count += 1;
  }

  /** FIFO, but a waiter blocked by its own resource's quota does not hold back the others. */
  private serve(): void {
    for (const waiter of [...this.queue]) {
      if (!this.fits(waiter.owner)) continue;
      this.queue = this.queue.filter((entry) => entry !== waiter);
      this.take(waiter.owner);
      waiter.grant();
    }
  }

  /** Only the caller's own sessions: another resource's activity is not its business. */
  private quotaError(owner: string): DriverError {
    return new DriverError(
      "POOL_TIMEOUT",
      `no interactive session slot became free within ${this.limits.acquireTimeoutMs} ms for resource ${owner} ` +
        `(at most ${this.limits.perResource} per resource, ${this.limits.total} in all); its open sessions: ` +
        `${this.describeOwn(owner)}; ${this.count} of ${this.limits.total} sessions open in all`,
      { retryable: true },
    );
  }
}
