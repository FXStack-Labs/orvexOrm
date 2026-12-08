// driver/src/transport/connect-attempt.ts
// One attempt to open a database connection, whatever the protocol: bounded by
// connectTimeoutMs as a whole, abortable by a signal (resource stop). Once the attempt is
// over, every socket it created is destroyed, a late one (slow DNS answer) included,
// before it can authenticate.

import type { Socket } from "node:net";
import { DriverError } from "../protocol/envelope";
import type { SocketTracker } from "./socket";

const UNEXPECTED_MESSAGE = "unexpected error while opening the database connection";

type SocketGroup = { readonly track: SocketTracker; destroyAll(): void };

function socketGroup(): SocketGroup {
  const sockets: Socket[] = [];
  let closed = false;
  return {
    track(socket) {
      if (closed) socket.destroy();
      else sockets.push(socket);
      return socket;
    },
    destroyAll() {
      closed = true;
      for (const socket of sockets) socket.destroy();
    },
  };
}

function asConnectError(error: unknown): DriverError {
  if (!(error instanceof DriverError)) return new DriverError("INTERNAL_ERROR", UNEXPECTED_MESSAGE, {}, error);
  if (error.code !== "CONNECTION_LOST") return error;
  return new DriverError("CONNECT_FAILED", "the database server closed the connection while it was opening", {
    retryable: true,
  });
}

function timeoutError(timeoutMs: number): DriverError {
  return new DriverError("CONNECT_TIMEOUT", `the database connection did not open within ${timeoutMs} ms`, {
    retryable: true,
  });
}

export function abortError(signal: AbortSignal): DriverError {
  return signal.reason instanceof DriverError
    ? signal.reason
    : new DriverError("POOL_CLOSED", "the orvexorm driver is stopping");
}

/** Runs `open` with a tracker for its sockets; the result is destroyed if the signal fired meanwhile. */
export async function attemptConnection<C extends { destroy(): void }>(
  open: (track: SocketTracker) => Promise<C>,
  timeoutMs: number,
  signal?: AbortSignal,
): Promise<C> {
  if (signal?.aborted) throw abortError(signal);
  const group = socketGroup();
  let timer: ReturnType<typeof setTimeout> | undefined;
  let onAbort: (() => void) | undefined;
  const deadline = new Promise<never>((_resolve, reject) => {
    timer = setTimeout(() => {
      group.destroyAll();
      reject(timeoutError(timeoutMs));
    }, timeoutMs);
    onAbort = () => {
      group.destroyAll();
      reject(abortError(signal as AbortSignal));
    };
    signal?.addEventListener("abort", onAbort, { once: true });
  });
  try {
    const connection = await Promise.race([open(group.track), deadline]);
    if (signal?.aborted) connection.destroy();
    return connection;
  } catch (error) {
    group.destroyAll();
    throw asConnectError(error);
  } finally {
    clearTimeout(timer);
    if (onAbort !== undefined) signal?.removeEventListener("abort", onAbort);
  }
}
