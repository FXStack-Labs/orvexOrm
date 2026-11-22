// driver/src/postgres/channel.ts
// Message I/O over the current socket (plain, or TLS after SSLRequest). Reads are
// sequential: one waiter at a time. Asynchronous messages are absorbed in every state
// (plan §3.3): ParameterStatus goes to the onParameter hook, NoticeResponse to onNotice,
// NotificationResponse is dropped. Between commands, an ErrorResponse (the server ending
// the session: idle timeout, shutdown) is CONNECTION_LOST and anything else
// PROTOCOL_ERROR; either way the socket is closed. Asynchronous messages are bounded per
// command and per idle period (a flood fails the channel). Any socket or framing error fails
// the channel for good.

import type { Socket } from "node:net";
import { DriverError } from "../protocol/envelope";
import { protocolError } from "../transport/packet-reader";
import { mapConnectionLoss } from "../transport/socket";
import { type PgNotice, parseNotice, serverError } from "./errors";
import { type BackendMessage, DEFAULT_MAX_MESSAGE_BYTES, type PgFramer } from "./framing";
import { MessageReader } from "./reader";

type Waiter = { resolve(message: BackendMessage): void; reject(error: DriverError): void };

export type ChannelHooks = {
  onParameter(name: string, value: string): void;
  onNotice(notice: PgNotice): void;
};

/** Messages received ahead of the reads of the current command, at most. */
const MAX_READY_BYTES = DEFAULT_MAX_MESSAGE_BYTES;
/**
 * Asynchronous messages (ParameterStatus, NoticeResponse, NotificationResponse) a connection
 * may send between two commands: a few are legitimate (a reloaded setting), an endless
 * stream would keep the event loop busy and the pool would keep reusing the connection.
 */
const MAX_IDLE_ASYNC_MESSAGES = 64;
/** The same during one command (RAISE NOTICE in a loop is legitimate, up to a bound). */
const MAX_COMMAND_ASYNC_MESSAGES = 100_000;
const ASYNC_TYPES: ReadonlySet<string> = new Set(["S", "N", "A"]);

function idleMessageError(message: BackendMessage): DriverError {
  if (message.type !== "E") return protocolError("unsolicited message from an idle connection");
  const error = serverError(parseNotice(message.payload));
  return new DriverError("CONNECTION_LOST", "the database server ended the session", {
    ...error.details,
    retryable: true,
  });
}

export class PgChannel {
  private socket: Socket | null = null;
  private ready: BackendMessage[] = [];
  private readyBytes = 0;
  private waiter: Waiter | null = null;
  private failure: DriverError | null = null;
  /** A command (the opening sequence included) is waiting for server messages. */
  private busy = true;
  /** Asynchronous messages since the current command or idle period began. */
  private asyncMessages = 0;

  constructor(
    private readonly framer: PgFramer,
    private readonly hooks: ChannelHooks,
  ) {}

  private readonly onData = (chunk: Buffer): void => {
    try {
      for (const message of this.framer.push(chunk)) this.deliver(message);
    } catch (error) {
      this.abort(error instanceof DriverError ? error : protocolError("undecodable message"));
    }
  };

  private readonly onError = (error: Error): void => {
    this.fail(mapConnectionLoss(error));
  };

  private readonly onClose = (): void => {
    this.fail(new DriverError("CONNECTION_LOST", "the database server closed the connection", { retryable: true }));
  };

  /** True when the message was asynchronous and has been absorbed. */
  private absorb(message: BackendMessage): boolean {
    if (message.type === "S") {
      const reader = new MessageReader(message.payload);
      this.hooks.onParameter(reader.cstring(), reader.cstring());
      return true;
    }
    if (message.type === "N") {
      this.hooks.onNotice(parseNotice(message.payload));
      return true;
    }
    return message.type === "A";
  }

  private countAsync(message: BackendMessage): void {
    if (!ASYNC_TYPES.has(message.type)) return;
    this.asyncMessages += 1;
    const limit = this.busy ? MAX_COMMAND_ASYNC_MESSAGES : MAX_IDLE_ASYNC_MESSAGES;
    if (this.asyncMessages > limit) {
      throw protocolError(
        this.busy ? "too many asynchronous messages during one command" : "too many messages from an idle connection",
      );
    }
  }

  private deliver(message: BackendMessage): void {
    this.countAsync(message);
    if (this.absorb(message)) return;
    const waiter = this.waiter;
    this.waiter = null;
    if (waiter) {
      waiter.resolve(message);
      return;
    }
    if (!this.busy) throw idleMessageError(message);
    if (this.readyBytes + message.payload.length > MAX_READY_BYTES) throw protocolError("too much unread data");
    this.ready.push(message);
    this.readyBytes += message.payload.length;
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
    socket.resume();
  }

  /** Starts a command: nothing may be left unread. */
  beginCommand(): void {
    if (this.failure) throw this.failure;
    if (this.ready.length > 0) {
      const error = protocolError("unread message before a new command");
      this.abort(error);
      throw error;
    }
    this.busy = true;
    this.asyncMessages = 0;
  }

  /**
   * The command got its ReadyForQuery: the connection is idle until the next one. A message
   * that arrived in the same chunk as the last answer was queued while the command was still
   * busy; it was asked for by nobody, so it is handled as an idle message.
   */
  endCommand(): void {
    this.busy = false;
    this.asyncMessages = 0;
    const unsolicited = this.ready[0];
    if (unsolicited === undefined) return;
    this.ready = [];
    this.readyBytes = 0;
    this.abort(idleMessageError(unsolicited));
  }

  read(): Promise<BackendMessage> {
    const next = this.ready.shift();
    if (next !== undefined) {
      this.readyBytes -= next.payload.length;
      return Promise.resolve(next);
    }
    if (this.failure) return Promise.reject(this.failure);
    if (this.waiter) return Promise.reject(new DriverError("INTERNAL_ERROR", "concurrent reads on one connection"));
    return new Promise((resolve, reject) => {
      this.waiter = { resolve, reject };
    });
  }

  write(payload: Buffer): Promise<void> {
    const socket = this.socket;
    if (this.failure) return Promise.reject(this.failure);
    if (socket === null) return Promise.reject(new DriverError("INTERNAL_ERROR", "message channel has no socket"));
    return new Promise((resolve, reject) => {
      socket.write(payload, (error) => (error ? reject(mapConnectionLoss(error)) : resolve()));
    });
  }

  /** Writes without waiting for the flush (Terminate on close). */
  writeAndForget(payload: Buffer): void {
    this.write(payload).catch(() => undefined);
  }

  setMaxMessageBytes(bytes: number): void {
    this.framer.setMaxMessageBytes(bytes);
  }
}
