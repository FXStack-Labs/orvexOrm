// driver/src/mysql/framing.ts
// MySQL packet framing: 3-byte little-endian length + 1-byte sequence id. A payload of
// 16 MiB - 1 or more is split into full frames and ends with a shorter (maybe empty) one.
// One sequence counter is shared by both directions and restarts at 0 for every command.

import { ByteQueue } from "../transport/byte-queue";
import { protocolError } from "../transport/packet-reader";

export const MAX_FRAME_PAYLOAD = 0xffffff;
export const DEFAULT_MAX_PACKET_BYTES = 64 * 1024 * 1024;
/** Greeting and authentication packets are a few hundred bytes (an RSA key at most). */
export const HANDSHAKE_MAX_PACKET_BYTES = 64 * 1024;

const HEADER_BYTES = 4;
const SEQUENCE_MODULO = 256;

export class MysqlFramer {
  private readonly queue = new ByteQueue();
  private sequence = 0;
  /** Frames of a split payload received so far. */
  private parts: Buffer[] = [];
  private partsLength = 0;
  /**
   * The next frame does not carry the expected sequence id. It stays buffered: it may be an
   * unsolicited packet that starts a new sequence once the current command ends.
   */
  private outOfSequence = false;

  constructor(private maxPacketBytes = DEFAULT_MAX_PACKET_BYTES) {}

  /** Changes the largest accepted payload (raised once the connection is authenticated). */
  setMaxPacketBytes(bytes: number): void {
    this.maxPacketBytes = bytes;
  }

  /** Bytes received and not yet part of a returned payload (frames in progress included). */
  get buffered(): number {
    return this.queue.length + this.partsLength;
  }

  resetSequence(): void {
    this.sequence = 0;
    this.outOfSequence = false;
  }

  /** The next buffered frame is out of sequence (see push). */
  get stalled(): boolean {
    return this.outOfSequence;
  }

  private nextSequence(): number {
    const current = this.sequence;
    this.sequence = (this.sequence + 1) % SEQUENCE_MODULO;
    return current;
  }

  /**
   * Feeds received bytes; returns every payload completed by them, in order. Decoding stops
   * at a frame out of sequence: the payloads before it are still returned, and `stalled`
   * tells the caller, which decides whether the frame is an error or a new sequence.
   */
  push(chunk: Buffer): Buffer[] {
    this.queue.push(chunk);
    const payloads: Buffer[] = [];
    for (let payload = this.nextPayload(); payload !== null; payload = this.nextPayload()) payloads.push(payload);
    return payloads;
  }

  private nextPayload(): Buffer | null {
    while (this.queue.length >= HEADER_BYTES) {
      const header = this.queue.peek(HEADER_BYTES);
      const length = header.readUIntLE(0, 3);
      if (this.partsLength + length > this.maxPacketBytes) {
        // After authentication the limit is 64 MiB: a longer row closes the connection.
        throw protocolError(`packet larger than the size limit (${this.maxPacketBytes} bytes)`);
      }
      if (this.queue.length < HEADER_BYTES + length) return null;
      const seq = header[3];
      if (seq !== this.sequence) {
        this.outOfSequence = true;
        return null;
      }
      this.nextSequence();
      this.queue.take(HEADER_BYTES);
      const frame = this.queue.take(length);
      if (length === MAX_FRAME_PAYLOAD) {
        this.parts.push(frame);
        this.partsLength += length;
        continue;
      }
      return this.complete(frame);
    }
    return null;
  }

  private complete(last: Buffer): Buffer {
    if (this.parts.length === 0) return last;
    const payload = Buffer.concat([...this.parts, last], this.partsLength + last.length);
    this.parts = [];
    this.partsLength = 0;
    return payload;
  }

  /** Frames one outgoing payload, splitting it at 16 MiB - 1. */
  encode(payload: Buffer): Buffer {
    const frames: Buffer[] = [];
    let offset = 0;
    for (;;) {
      const length = Math.min(MAX_FRAME_PAYLOAD, payload.length - offset);
      const header = Buffer.alloc(HEADER_BYTES);
      header.writeUIntLE(length, 0, 3);
      header[3] = this.nextSequence();
      frames.push(header, payload.subarray(offset, offset + length));
      offset += length;
      if (length < MAX_FRAME_PAYLOAD) return Buffer.concat(frames);
    }
  }
}
