// driver/src/mysql/connection.ts
// One authenticated MySQL / MariaDB connection. J2 covers opening, ping and closing;
// queries arrive in J3, the pool in J4.

import type { Socket } from "node:net";
import { DriverError } from "../protocol/envelope";
import type { PacketChannel } from "./channel";
import { type Established, establish, type MysqlConnectParams } from "./connect";
import { COMMAND, PACKET } from "./constants";
import { parseErrPacket } from "./err-packet";
import type { Flavor } from "./handshake";
import { parseOkPacket } from "./ok-packet";

export type { MysqlConnectParams } from "./connect";

const UNEXPECTED_MESSAGE = "unexpected error while opening the database connection";

function commandTimeoutError(timeoutMs: number): DriverError {
  return new DriverError("CONNECTION_LOST", `the database server did not answer within ${timeoutMs} ms`, {
    retryable: true,
  });
}

export class MysqlConnection {
  private readonly socket: Socket;
  private readonly channel: PacketChannel;
  readonly serverVersion: string;
  readonly flavor: Flavor;
  readonly connectionId: number;
  readonly tls: boolean;
  readonly authMethod: string;

  constructor(
    established: Established,
    private readonly commandTimeoutMs: number,
  ) {
    this.socket = established.socket;
    this.channel = established.channel;
    this.serverVersion = established.greeting.serverVersion;
    this.flavor = established.greeting.flavor;
    this.connectionId = established.greeting.connectionId;
    this.tls = established.tls;
    this.authMethod = established.authMethod;
  }

  /**
   * Bounds one command: when the server does not answer in time, the connection is closed
   * (its state is unknown) and the command fails with a retryable CONNECTION_LOST.
   */
  private async withDeadline<T>(command: Promise<T>): Promise<T> {
    let timer: ReturnType<typeof setTimeout> | undefined;
    const deadline = new Promise<never>((_resolve, reject) => {
      timer = setTimeout(() => {
        const error = commandTimeoutError(this.commandTimeoutMs);
        this.channel.abort(error);
        reject(error);
      }, this.commandTimeoutMs);
    });
    try {
      return await Promise.race([command, deadline]);
    } finally {
      clearTimeout(timer);
    }
  }

  private async exchange(payload: Buffer): Promise<Buffer> {
    await this.channel.write(payload);
    return this.channel.read();
  }

  /** COM_PING: resolves once the server answers OK, within the command timeout. */
  async ping(): Promise<void> {
    this.channel.beginCommand();
    const reply = await this.withDeadline(this.exchange(Buffer.from([COMMAND.PING])));
    this.channel.endCommand();
    if (reply[0] === PACKET.ERR) {
      const error = parseErrPacket(reply);
      throw new DriverError("DB_ERROR", `ping failed (server error ${error.errno})`, {
        dbCode: error.errno,
        dbMessage: error.message,
      });
    }
    parseOkPacket(reply);
  }

  /** COM_QUIT without waiting for the server, then the socket is ended. */
  close(): void {
    this.channel.resetSequence();
    this.channel.write(Buffer.from([COMMAND.QUIT])).catch(() => undefined);
    this.socket.end();
  }

  /** Immediate, synchronous teardown (resource stop). */
  destroy(): void {
    this.socket.destroy();
  }
}

function asConnectError(error: unknown): DriverError {
  if (!(error instanceof DriverError)) return new DriverError("INTERNAL_ERROR", UNEXPECTED_MESSAGE);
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

/**
 * Sockets of one opening attempt. Once the attempt is over (timeout or error), a socket
 * created later (a slow DNS answer) is destroyed at once, before it can authenticate.
 */
function socketGroup(): { track: <T extends Socket>(socket: T) => T; destroyAll: () => void } {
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

/** Opens and authenticates a connection, bounded by connectTimeoutMs as a whole. */
export async function connectMysql(params: MysqlConnectParams): Promise<MysqlConnection> {
  const group = socketGroup();
  let timer: ReturnType<typeof setTimeout> | undefined;
  const deadline = new Promise<never>((_resolve, reject) => {
    timer = setTimeout(() => {
      group.destroyAll();
      reject(timeoutError(params.connectTimeoutMs));
    }, params.connectTimeoutMs);
  });
  try {
    const done = await Promise.race([establish(params, group.track), deadline]);
    return new MysqlConnection(done, params.commandTimeoutMs ?? params.connectTimeoutMs);
  } catch (error) {
    group.destroyAll();
    throw asConnectError(error);
  } finally {
    clearTimeout(timer);
  }
}
