// driver/tests/support/fake-socket.ts
// A stand-in for net.Socket at the channel level: the test pushes chunks with emit("data"),
// writes are acknowledged at once and destroy() is recorded. Lets a test decide exactly
// which bytes arrive in one chunk, which a real socket cannot guarantee.

import { EventEmitter } from "node:events";
import type { Socket } from "node:net";

export class FakeSocket extends EventEmitter {
  destroyed = false;
  readonly written: Buffer[] = [];

  resume(): this {
    return this;
  }

  pause(): this {
    return this;
  }

  write(data: Buffer, callback?: (error?: Error | null) => void): boolean {
    this.written.push(data);
    callback?.(null);
    return true;
  }

  destroy(): this {
    this.destroyed = true;
    return this;
  }

  receive(chunk: Buffer): void {
    this.emit("data", chunk);
  }

  asSocket(): Socket {
    return this as unknown as Socket;
  }
}
