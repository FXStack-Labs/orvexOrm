// driver/tests/support/fake-pg-server.ts
// Scripted PostgreSQL server for unit tests: hostile or rare exchanges (forged SCRAM, bytes
// injected after "S", COPY, parameters turned off, cancel requests...). One script runs per
// accepted connection; a CancelRequest connection is recorded instead of scripted.

import { createServer, type Server, type Socket } from "node:net";

export type FrontendMessage = { readonly type: string; readonly payload: Buffer };
export type CancelSeen = { readonly processId: number; readonly secretKey: Buffer };

export type FakePgClient = {
  /** The untyped first message (StartupMessage or SSLRequest), without its length. */
  readUntyped(): Promise<Buffer>;
  read(): Promise<FrontendMessage>;
  /** Reads until a message of this type, returning every message read. */
  readUntil(type: string): Promise<FrontendMessage[]>;
  send(type: string, payload?: Buffer): void;
  sendRaw(bytes: Buffer): void;
  close(): void;
  readonly socket: Socket;
};

export type FakePgServer = {
  readonly port: number;
  readonly cancels: CancelSeen[];
  scriptErrors(): readonly unknown[];
  close(): Promise<void>;
};

export type PgScript = (client: FakePgClient) => Promise<void>;

const CANCEL_CODE = 80877102;
const SSL_CODE = 80877103;

export function message(type: string, payload: Buffer = Buffer.alloc(0)): Buffer {
  const header = Buffer.alloc(5);
  header.write(type, 0, "latin1");
  header.writeInt32BE(payload.length + 4, 1);
  return Buffer.concat([header, payload]);
}

function createClient(socket: Socket, onCancel: (cancel: CancelSeen) => void): FakePgClient {
  let buffer = Buffer.alloc(0);
  let untypedPhase = true;
  const waiters: Array<(packet: Buffer) => void> = [];
  const ready: Buffer[] = [];
  const deliver = (packet: Buffer) => {
    const waiter = waiters.shift();
    if (waiter) waiter(packet);
    else ready.push(packet);
  };
  socket.on("error", () => undefined);
  socket.on("data", (chunk) => {
    buffer = Buffer.concat([buffer, chunk]);
    for (;;) {
      const headerBytes = untypedPhase ? 0 : 1;
      if (buffer.length < headerBytes + 4) return;
      const length = buffer.readInt32BE(headerBytes);
      if (buffer.length < headerBytes + length) return;
      const packet = buffer.subarray(0, headerBytes + length);
      buffer = buffer.subarray(headerBytes + length);
      if (untypedPhase && packet.length === 16 && packet.readInt32BE(4) === CANCEL_CODE) {
        onCancel({ processId: packet.readInt32BE(8), secretKey: Buffer.from(packet.subarray(12)) });
        socket.end();
        return;
      }
      // After the StartupMessage (not after an SSLRequest), every message is typed.
      if (untypedPhase && !(packet.length === 8 && packet.readInt32BE(4) === SSL_CODE)) untypedPhase = false;
      deliver(packet);
    }
  });
  const nextPacket = () => {
    const packet = ready.shift();
    return packet ? Promise.resolve(packet) : new Promise<Buffer>((resolve) => waiters.push(resolve));
  };
  const client: FakePgClient = {
    socket,
    async readUntyped() {
      const packet = await nextPacket();
      return packet.subarray(4);
    },
    async read() {
      const packet = await nextPacket();
      return { type: String.fromCharCode(packet[0] as number), payload: packet.subarray(5) };
    },
    async readUntil(type) {
      const seen: FrontendMessage[] = [];
      for (;;) {
        const next = await client.read();
        seen.push(next);
        if (next.type === type) return seen;
      }
    },
    send(type, payload) {
      socket.write(message(type, payload));
    },
    sendRaw(bytes) {
      socket.write(bytes);
    },
    close() {
      socket.end();
    },
  };
  return client;
}

export async function startFakePgServer(script: PgScript): Promise<FakePgServer> {
  const errors: unknown[] = [];
  const cancels: CancelSeen[] = [];
  const sockets = new Set<Socket>();
  const server: Server = createServer((socket) => {
    sockets.add(socket);
    socket.on("close", () => sockets.delete(socket));
    const client = createClient(socket, (cancel) => cancels.push(cancel));
    // A cancel connection never reaches the script: wait for its first packet first.
    void client
      .readUntyped()
      .then((first) => script(withFirst(client, first)))
      .catch((error: unknown) => errors.push(error));
  });
  await new Promise<void>((resolve) => server.listen(0, "127.0.0.1", resolve));
  const address = server.address();
  const port = typeof address === "object" && address !== null ? address.port : 0;
  return {
    port,
    cancels,
    scriptErrors: () => errors,
    async close() {
      for (const socket of sockets) socket.destroy();
      await new Promise<void>((resolve) => server.close(() => resolve()));
    },
  };
}

/** The script reads the first untyped message again through readUntyped. */
function withFirst(client: FakePgClient, first: Buffer): FakePgClient {
  let pending: Buffer | null = first;
  return {
    ...client,
    async readUntyped() {
      if (pending !== null) {
        const value = pending;
        pending = null;
        return value;
      }
      return client.readUntyped();
    },
  };
}

// ─── Backend messages ───

function int32(value: number): Buffer {
  const buffer = Buffer.alloc(4);
  buffer.writeInt32BE(value);
  return buffer;
}

function int16(value: number): Buffer {
  const buffer = Buffer.alloc(2);
  buffer.writeInt16BE(value);
  return buffer;
}

function cstring(text: string): Buffer {
  return Buffer.from(`${text}\0`, "utf8");
}

export const pg = {
  auth: (code: number, data: Buffer = Buffer.alloc(0)) => message("R", Buffer.concat([int32(code), data])),
  parameter: (name: string, value: string) => message("S", Buffer.concat([cstring(name), cstring(value)])),
  keyData: (processId: number, key: Buffer) => message("K", Buffer.concat([int32(processId), key])),
  ready: (status = "I") => message("Z", Buffer.from(status, "latin1")),
  parseComplete: () => message("1"),
  bindComplete: () => message("2"),
  noData: () => message("n"),
  complete: (tag: string) => message("C", cstring(tag)),
  fields: (entries: Record<string, string>) =>
    Buffer.concat([
      ...Object.entries(entries).map(([key, value]) => Buffer.from(`${key}${value}\0`, "utf8")),
      Buffer.from([0]),
    ]),
  error: (code: string, text = "server says no", severity = "ERROR", extra: Record<string, string> = {}) =>
    message("E", pg.fields({ S: severity, V: severity, C: code, M: text, ...extra })),
  notice: (severity: string) => message("N", pg.fields({ S: severity, V: severity, C: "01000", M: "careful" })),
  notification: () => message("A", Buffer.concat([int32(1), cstring("chan"), cstring("payload")])),
  rowDescription: (columns: ReadonlyArray<readonly [string, number]>) =>
    message(
      "T",
      Buffer.concat([
        int16(columns.length),
        ...columns.map(([name, oid]) =>
          Buffer.concat([cstring(name), int32(0), int16(0), int32(oid), int16(-1), int32(-1), int16(0)]),
        ),
      ]),
    ),
  dataRow: (values: ReadonlyArray<string | null>) =>
    message(
      "D",
      Buffer.concat([
        int16(values.length),
        ...values.map((value) =>
          value === null ? int32(-1) : Buffer.concat([int32(Buffer.byteLength(value)), Buffer.from(value, "utf8")]),
        ),
      ]),
    ),
  copyIn: () => message("G", Buffer.concat([Buffer.from([0]), int16(0)])),
};

export const SECRET_KEY = Buffer.from([9, 8, 7, 6]);
export const PROCESS_ID = 4242;

/** Server parameters a compliant server reports after authentication. */
export function serverParameters(overrides: Record<string, string> = {}): Buffer {
  const values: Record<string, string> = {
    server_version: "17.2",
    client_encoding: "UTF8",
    standard_conforming_strings: "on",
    DateStyle: "ISO, MDY",
    ...overrides,
  };
  return Buffer.concat(Object.entries(values).map(([name, value]) => pg.parameter(name, value)));
}

/** Reads the StartupMessage, trusts the client, reports parameters, key data, ReadyForQuery. */
export async function acceptStartup(client: FakePgClient, overrides: Record<string, string> = {}): Promise<Buffer> {
  const startup = await client.readUntyped();
  client.sendRaw(
    Buffer.concat([pg.auth(0), serverParameters(overrides), pg.keyData(PROCESS_ID, SECRET_KEY), pg.ready()]),
  );
  return startup;
}

/** Parameters of a StartupMessage body (after the protocol version). */
export function startupFields(body: Buffer): Map<string, string> {
  const parts = body.subarray(4).toString("utf8").split("\0");
  const fields = new Map<string, string>();
  for (let index = 0; index + 1 < parts.length; index += 2) {
    const key = parts[index] as string;
    if (key === "") break;
    fields.set(key, parts[index + 1] as string);
  }
  return fields;
}

/** Answers one extended query (P B D E S) with a result set and a tag. */
export async function answerQuery(
  client: FakePgClient,
  columns: ReadonlyArray<readonly [string, number]>,
  rows: ReadonlyArray<ReadonlyArray<string | null>>,
  tag: string,
  status = "I",
): Promise<FrontendMessage[]> {
  const seen = await client.readUntil("S");
  const description = columns.length === 0 ? pg.noData() : pg.rowDescription(columns);
  client.sendRaw(
    Buffer.concat([
      pg.parseComplete(),
      pg.bindComplete(),
      description,
      ...rows.map((row) => pg.dataRow(row)),
      pg.complete(tag),
      pg.ready(status),
    ]),
  );
  return seen;
}
