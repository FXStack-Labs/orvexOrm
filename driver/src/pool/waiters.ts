// driver/src/pool/waiters.ts
// FIFO queue of requests waiting for a pooled connection, each with its own deadline.

import type { DriverError } from "../protocol/envelope";
import type { PoolConnection } from "./types";

type Waiter<C extends PoolConnection> = {
  readonly resolve: (connection: C) => void;
  readonly reject: (error: DriverError) => void;
  timer: ReturnType<typeof setTimeout> | undefined;
};

export class WaiterQueue<C extends PoolConnection> {
  private queue: Waiter<C>[] = [];

  get length(): number {
    return this.queue.length;
  }

  /** Enqueues a request; `onTimeout` gives the error once timeoutMs is over. */
  add(timeoutMs: number, onTimeout: () => DriverError): Promise<C> {
    return new Promise<C>((resolve, reject) => {
      const waiter: Waiter<C> = { resolve, reject, timer: undefined };
      waiter.timer = setTimeout(() => {
        this.queue = this.queue.filter((other) => other !== waiter);
        reject(onTimeout());
      }, timeoutMs);
      this.queue.push(waiter);
    });
  }

  /** Hands the connection to the oldest waiter; false when nobody waits. */
  serve(connection: C): boolean {
    const waiter = this.queue.shift();
    if (waiter === undefined) return false;
    clearTimeout(waiter.timer);
    waiter.resolve(connection);
    return true;
  }

  rejectAll(error: DriverError): void {
    const waiting = this.queue;
    this.queue = [];
    for (const waiter of waiting) {
      clearTimeout(waiter.timer);
      waiter.reject(error);
    }
  }
}
