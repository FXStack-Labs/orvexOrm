// driver/src/mysql/channel.ts
// Packet I/O over the current socket (plain, then TLS after the upgrade). Reads are
// sequential: one waiter at a time. Any socket or framing error fails the channel for good.
// Between commands the channel is idle: a packet received then was asked for by nobody.
// An ERR (MySQL 8.0.24+ sends 4031 before closing an idle connection) is CONNECTION_LOST,
// anything else is PROTOCOL_ERROR; either way the socket is closed. An unsolicited packet
// can arrive in the same chunk as the last packet of a command, with a sequence restarted
// at 0: the framer keeps it buffered, the command still gets its last packet, and the
// packet is decoded again as an idle one once the command ends.

import type { Socket } from "node:net";
import { DriverError } from "../protocol/envelope";
import { protocolError } from "../transport/packet-reader";
import { mapConnectionLoss } from "../transport/socket";
import { PACKET } from "./constants";
import { parseErrPacket } from "./err-packet";
import { DEFAULT_MAX_PACKET_BYTES, type MysqlFramer } from "./framing";

type Waiter = { resolve(payload: Buffer): void; reject(error: DriverError): void };

/** Payloads received ahead of the reads of the current command, at most. */
const MAX_READY_BYTES = DEFAULT_MAX_PACKET_BYTES;
const OUT_OF_SEQUENCE = "packet out of sequence";

function idlePacketError(payload: Buffer): DriverError {
  if (payload[0] !== PACKET.ERR) return protocolError("unsolicited packet from an idle connection");
  try {
    const error = parseErrPacket(payload);
    return new DriverError(
      "CONNECTION_LOST",
      `the database server closed the connection (server error ${error.errno})`,
      {
        dbCode: error.errno,
        dbMessage: error.message,
        retryable: true,
      },
    );
  } catch {
    return protocolError("unsolicited packet from an idle connection");
  }
}

export class PacketChannel {
  private socket: Socket | null = null;
  private ready: Buffer[] = [];
  private readyBytes = 0;
  private waiter: Waiter | null = null;
  private failure: DriverError | null = null;
  /** A command (the opening sequence included) is waiting for server packets. */
  private busy = true;

  constructor(private readonly framer: MysqlFramer) {}

  private readonly onData = (chunk: Buffer): void => {
    try {
      for (const payload of this.framer.push(chunk)) this.deliver(payload);
      this.checkSequence();
    } catch (error) {
      this.abort(error instanceof DriverError ? error : protocolError("undecodable packet"));
    }
  };

  private readonly onError = (error: Error): void => {
    // While opening, connect turns CONNECTION_LOST into CONNECT_FAILED.
    this.fail(mapConnectionLoss(error));
  };

  private readonly onClose = (): void => {
    this.fail(new DriverError("CONNECTION_LOST", "the database server closed the connection", { retryable: true }));
  };

  private deliver(payload: Buffer): void {
    const waiter = this.waiter;
    this.waiter = null;
    if (waiter) {
      waiter.resolve(payload);
      return;
    }
    if (!this.busy) throw idlePacketError(payload);
    if (this.readyBytes + payload.length > MAX_READY_BYTES) throw protocolError("too much unread data");
    this.ready.push(payload);
    this.readyBytes += payload.length;
  }

  /**
   * A frame out of sequence is an error when a read waits for it, when the connection is
   * idle (the sequence was reset) or when too much piles up behind it. Otherwise the command
   * may be about to end: endCommand decodes it again from sequence 0.
   */
  private checkSequence(): void {
    if (!this.framer.stalled) return;
    if (this.waiter !== null || !this.busy || this.framer.buffered > MAX_READY_BYTES) {
      throw protocolError(OUT_OF_SEQUENCE);
    }
  }

  private fail(error: DriverError): void {
    this.failure ??= error;
    const waiter = this.waiter;
    this.waiter = null;
    waiter?.reject(this.failure);
  }

  /** No socket or framing error so far. */
  get isOpen(): boolean {
    return this.failure === null;
  }

  /** Fails the channel and closes the socket. */
  abort(error: DriverError): void {
    this.fail(error);
    this.socket?.destroy();
  }

  attach(socket: Socket): void {
    this.socket = socket;
    socket.on("data", this.onData);
    socket.on("error", this.onError);
    socket.on("close", this.onClose);
  }

  /**
   * Stops reading the plain socket before the TLS upgrade. Anything already received is
   * clear text nobody asked for (an injection before the handshake): PROTOCOL_ERROR.
   */
  detach(): Socket {
    const socket = this.socket;
    if (socket === null) throw new DriverError("INTERNAL_ERROR", "packet channel has no socket");
    if (this.failure) throw this.failure;
    if (this.ready.length > 0 || this.framer.buffered > 0) {
      throw protocolError("clear-text data received after the TLS request");
    }
    socket.off("data", this.onData);
    socket.off("error", this.onError);
    socket.off("close", this.onClose);
    socket.pause();
    this.socket = null;
    return socket;
  }

  /** Starts a command: nothing may be left unread, and the sequence restarts at 0. */
  beginCommand(): void {
    if (this.failure) throw this.failure;
    if (this.ready.length > 0) {
      const error = protocolError("unread packet before a new command");
      this.abort(error);
      throw error;
    }
    this.busy = true;
    this.framer.resetSequence();
  }

  /**
   * The command got its last packet: the connection is idle until the next one. A packet
   * left unread, or buffered out of sequence behind the last one, was asked for by nobody.
   */
  endCommand(): void {
    this.busy = false;
    // An unsolicited server packet (idle timeout ERR) starts a new sequence at 0.
    this.framer.resetSequence();
    const queued = this.ready[0];
    this.ready = [];
    this.readyBytes = 0;
    try {
      const unsolicited = queued ?? this.framer.push(Buffer.alloc(0))[0];
      if (unsolicited !== undefined) this.abort(idlePacketError(unsolicited));
      else if (this.framer.stalled) this.abort(protocolError(OUT_OF_SEQUENCE));
    } catch (error) {
      this.abort(error instanceof DriverError ? error : protocolError("undecodable packet"));
    }
  }

  read(): Promise<Buffer> {
    const next = this.ready.shift();
    if (next !== undefined) {
      this.readyBytes -= next.length;
      return Promise.resolve(next);
    }
    if (this.failure) return Promise.reject(this.failure);
    if (this.framer.stalled) {
      this.abort(protocolError(OUT_OF_SEQUENCE));
      return Promise.reject(this.failure);
    }
    if (this.waiter) return Promise.reject(new DriverError("INTERNAL_ERROR", "concurrent reads on one connection"));
    return new Promise((resolve, reject) => {
      this.waiter = { resolve, reject };
    });
  }

  write(payload: Buffer): Promise<void> {
    const socket = this.socket;
    if (this.failure) return Promise.reject(this.failure);
    if (socket === null) return Promise.reject(new DriverError("INTERNAL_ERROR", "packet channel has no socket"));
    const frames = this.framer.encode(payload);
    return new Promise((resolve, reject) => {
      socket.write(frames, (error) => (error ? reject(mapConnectionLoss(error)) : resolve()));
    });
  }

  resetSequence(): void {
    this.framer.resetSequence();
  }
}
