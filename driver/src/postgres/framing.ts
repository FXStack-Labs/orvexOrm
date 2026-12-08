// driver/src/postgres/framing.ts
// Backend message framing (protocol 3.0): 1-byte type + 4-byte big-endian length that
// counts itself. A message is cut only once all of it is received, and a length above the
// limit is refused from its header, before anything is allocated.

import { ByteQueue } from "../transport/byte-queue";
import { protocolError } from "../transport/packet-reader";

export type BackendMessage = { readonly type: string; readonly payload: Buffer };

export const DEFAULT_MAX_MESSAGE_BYTES = 64 * 1024 * 1024;
/** Startup and authentication messages are small (a SCRAM exchange is under 1 KiB). */
export const STARTUP_MAX_MESSAGE_BYTES = 64 * 1024;

const HEADER_BYTES = 5;
const LENGTH_BYTES = 4;

export class PgFramer {
  private readonly queue = new ByteQueue();

  constructor(private maxMessageBytes = DEFAULT_MAX_MESSAGE_BYTES) {}

  setMaxMessageBytes(bytes: number): void {
    this.maxMessageBytes = bytes;
  }

  /** Bytes received and not yet part of a returned message. */
  get buffered(): number {
    return this.queue.length;
  }

  /** Feeds received bytes; returns every message completed by them, in order. */
  push(chunk: Buffer): BackendMessage[] {
    this.queue.push(chunk);
    const messages: BackendMessage[] = [];
    for (let message = this.next(); message !== null; message = this.next()) messages.push(message);
    return messages;
  }

  private next(): BackendMessage | null {
    if (this.queue.length < HEADER_BYTES) return null;
    const header = this.queue.peek(HEADER_BYTES);
    const length = header.readUInt32BE(1);
    if (length < LENGTH_BYTES) throw protocolError("invalid message length");
    // The limit is named: a row above it (64 MiB by default, whatever maxResultBytes) is a
    // PROTOCOL_ERROR that closes the connection, not RESULT_TOO_LARGE.
    if (length - LENGTH_BYTES > this.maxMessageBytes) {
      throw protocolError(`message larger than the size limit (${this.maxMessageBytes} bytes)`);
    }
    if (this.queue.length < 1 + length) return null;
    const type = String.fromCharCode(header[0] as number);
    this.queue.take(HEADER_BYTES);
    const payload = this.queue.take(length - LENGTH_BYTES);
    return { type, payload };
  }
}
