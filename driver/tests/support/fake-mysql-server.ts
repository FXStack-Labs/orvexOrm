// driver/tests/support/fake-mysql-server.ts
// Scripted MySQL server for hostile or rare exchanges (truncated frames, wrong sequence ids,
// unknown plugins, mute server...). One script runs per accepted connection.

import { createServer, type Server, type Socket } from "node:net";

export type ClientPacket = { readonly seq: number; readonly payload: Buffer };

export type FakeClient = {
  /** Sends one framed packet; byteByByte writes every byte in its own TCP write. */
  send(payload: Buffer, seq: number, options?: { byteByByte?: boolean }): Promise<void>;
  /** Sends one framed packet with the next sequence id (after the last packet read or replied). */
  reply(payload: Buffer): Promise<void>;
  sendRaw(bytes: Buffer): void;
  read(): Promise<ClientPacket>;
  close(): void;
  readonly socket: Socket;
};

export type FakeServer = {
  readonly port: number;
  bytesReceived(): number;
  connections(): number;
  scriptErrors(): readonly unknown[];
  close(): Promise<void>;
};

export type Script = (client: FakeClient) => Promise<void>;

export type FakeServerOptions = {
  /** Every framed packet the script sends is written one byte per TCP write. */
  readonly byteByByte?: boolean;
};

function frame(payload: Buffer, seq: number): Buffer {
  const header = Buffer.alloc(4);
  header.writeUIntLE(payload.length, 0, 3);
  header[3] = seq & 0xff;
  return Buffer.concat([header, payload]);
}

function tick(): Promise<void> {
  return new Promise((resolve) => setTimeout(resolve, 1));
}

function createClient(socket: Socket, onBytes: (count: number) => void, defaults: FakeServerOptions = {}): FakeClient {
  let buffer = Buffer.alloc(0);
  let nextSeq = 0;
  const waiters: Array<(packet: ClientPacket) => void> = [];
  const ready: ClientPacket[] = [];
  socket.on("data", (chunk) => {
    onBytes(chunk.length);
    buffer = Buffer.concat([buffer, chunk]);
    while (buffer.length >= 4) {
      const length = buffer.readUIntLE(0, 3);
      if (buffer.length < 4 + length) break;
      const packet = { seq: buffer[3] ?? 0, payload: buffer.subarray(4, 4 + length) };
      buffer = buffer.subarray(4 + length);
      const waiter = waiters.shift();
      if (waiter) waiter(packet);
      else ready.push(packet);
    }
  });
  const client: FakeClient = {
    socket,
    async send(payload, seq, options = {}) {
      const bytes = frame(payload, seq);
      if (!(options.byteByByte ?? defaults.byteByByte)) {
        socket.write(bytes);
        return;
      }
      for (const byte of bytes) {
        socket.write(Buffer.from([byte]));
        await tick();
      }
    },
    reply(payload) {
      const seq = nextSeq;
      nextSeq = (nextSeq + 1) % 256;
      return client.send(payload, seq);
    },
    sendRaw(bytes) {
      socket.write(bytes);
    },
    read() {
      const next = ready.shift();
      const remember = (packet: ClientPacket): ClientPacket => {
        nextSeq = (packet.seq + 1) % 256;
        return packet;
      };
      if (next) return Promise.resolve(remember(next));
      return new Promise((resolve) => waiters.push((packet) => resolve(remember(packet))));
    },
    close() {
      socket.destroy();
    },
  };
  return client;
}

export async function startFakeServer(
  script: Script,
  host = "127.0.0.1",
  options: FakeServerOptions = {},
): Promise<FakeServer> {
  let received = 0;
  let accepted = 0;
  const errors: unknown[] = [];
  const sockets = new Set<Socket>();
  const server: Server = createServer((socket) => {
    accepted += 1;
    sockets.add(socket);
    socket.setNoDelay(true);
    socket.on("error", () => undefined);
    socket.on("close", () => sockets.delete(socket));
    const client = createClient(
      socket,
      (count) => {
        received += count;
      },
      options,
    );
    script(client).catch((error: unknown) => errors.push(error));
  });
  await new Promise<void>((resolve) => server.listen(0, host, resolve));
  const address = server.address();
  if (address === null || typeof address === "string") throw new Error("fake server has no TCP address");
  return {
    port: address.port,
    bytesReceived: () => received,
    connections: () => accepted,
    scriptErrors: () => errors,
    close: () =>
      new Promise<void>((resolve) => {
        for (const socket of sockets) socket.destroy();
        server.close(() => resolve());
      }),
  };
}

/** Same scripted server on a Unix socket path. */
export async function startFakeSocketServer(script: Script, path: string): Promise<FakeServer> {
  const errors: unknown[] = [];
  const server = createServer((socket) => {
    socket.on("error", () => undefined);
    script(createClient(socket, () => undefined)).catch((error: unknown) => errors.push(error));
  });
  await new Promise<void>((resolve) => server.listen(path, resolve));
  return {
    port: 0,
    bytesReceived: () => 0,
    connections: () => 0,
    scriptErrors: () => errors,
    close: () => new Promise<void>((resolve) => server.close(() => resolve())),
  };
}
