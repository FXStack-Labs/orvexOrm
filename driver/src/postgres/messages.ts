// driver/src/postgres/messages.ts
// Frontend messages of protocol 3.0 that the driver sends. Queries always go through the
// extended protocol with the unnamed statement and portal (plan §3.3): no simple-protocol
// message ever carries user SQL.

const PROTOCOL_3_0 = 196608;
const SSL_REQUEST_CODE = 80877103;
const CANCEL_REQUEST_CODE = 80877102;
const NULL_LENGTH = -1;
const TEXT_FORMAT = 0;

function cstring(text: string): Buffer {
  return Buffer.from(`${text}\0`, "utf8");
}

function int16(value: number): Buffer {
  const buffer = Buffer.alloc(2);
  buffer.writeInt16BE(value);
  return buffer;
}

/** Counts in Parse and Bind are unsigned: PostgreSQL accepts up to 65535 parameters. */
function uint16(value: number): Buffer {
  const buffer = Buffer.alloc(2);
  buffer.writeUInt16BE(value);
  return buffer;
}

function int32(value: number): Buffer {
  const buffer = Buffer.alloc(4);
  buffer.writeInt32BE(value);
  return buffer;
}

/** Type byte, then a length that counts itself and the body. */
function message(type: string, ...body: Buffer[]): Buffer {
  const content = Buffer.concat(body);
  const header = Buffer.alloc(5);
  header.write(type, 0, "latin1");
  header.writeInt32BE(content.length + 4, 1);
  return Buffer.concat([header, content]);
}

/** Untyped message (startup phase): a length that counts itself, then the body. */
function untyped(...body: Buffer[]): Buffer {
  const content = Buffer.concat(body);
  return Buffer.concat([int32(content.length + 4), content]);
}

export function startupMessage(parameters: ReadonlyArray<readonly [string, string]>): Buffer {
  const pairs = parameters.flatMap(([key, value]) => [cstring(key), cstring(value)]);
  return untyped(int32(PROTOCOL_3_0), ...pairs, Buffer.from([0]));
}

export function sslRequest(): Buffer {
  return untyped(int32(SSL_REQUEST_CODE));
}

/** Sent on its own connection; the secret key is 4 bytes in protocol 3.0. */
export function cancelRequest(processId: number, secretKey: Buffer): Buffer {
  return untyped(int32(CANCEL_REQUEST_CODE), int32(processId), secretKey);
}

export function passwordMessage(text: string): Buffer {
  return message("p", cstring(text));
}

export function saslInitialResponse(mechanism: string, data: Buffer): Buffer {
  return message("p", cstring(mechanism), int32(data.length), data);
}

export function saslResponse(data: Buffer): Buffer {
  return message("p", data);
}

/** Unnamed statement; an OID of 0 lets the server infer the parameter type. */
export function parse(sql: string, parameterTypes: readonly number[]): Buffer {
  return message("P", cstring(""), cstring(sql), uint16(parameterTypes.length), ...parameterTypes.map(int32));
}

/** Unnamed portal of the unnamed statement; every result column in text format. */
export function bind(values: ReadonlyArray<Buffer | null>, formats: readonly number[]): Buffer {
  const encoded = values.flatMap((value) => (value === null ? [int32(NULL_LENGTH)] : [int32(value.length), value]));
  return message(
    "B",
    cstring(""),
    cstring(""),
    uint16(formats.length),
    ...formats.map(int16),
    uint16(values.length),
    ...encoded,
    int16(1),
    int16(TEXT_FORMAT),
  );
}

export function describePortal(): Buffer {
  return message("D", Buffer.from("P", "latin1"), cstring(""));
}

/** Every row of the unnamed portal (0 = no limit). */
export function execute(): Buffer {
  return message("E", cstring(""), int32(0));
}

export function sync(): Buffer {
  return message("S");
}

export function terminate(): Buffer {
  return message("X");
}

export function copyFail(reason: string): Buffer {
  return message("f", cstring(reason));
}
