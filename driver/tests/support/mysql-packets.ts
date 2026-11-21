// driver/tests/support/mysql-packets.ts
// Server-side MySQL packets for tests, written from the protocol documentation.

import { createHash } from "node:crypto";
import { CAPABILITIES as C } from "../../src/mysql/constants";

export const MYSQL_SERVER_CAPS =
  C.LONG_PASSWORD |
  C.FOUND_ROWS |
  C.CONNECT_WITH_DB |
  C.COMPRESS |
  C.LOCAL_FILES |
  C.PROTOCOL_41 |
  C.SSL |
  C.TRANSACTIONS |
  C.SECURE_CONNECTION |
  C.MULTI_STATEMENTS |
  C.MULTI_RESULTS |
  C.PLUGIN_AUTH |
  C.CONNECT_ATTRS |
  C.PLUGIN_AUTH_LENENC_DATA |
  C.SESSION_TRACK |
  C.DEPRECATE_EOF |
  C.QUERY_ATTRIBUTES;

export const NONCE = Buffer.from("0123456789abcdefghij");

export type GreetingSpec = {
  version?: string;
  connectionId?: number;
  capabilities?: number;
  charset?: number;
  nonce?: Buffer;
  plugin?: string;
};

/** HandshakeV10 payload. */
export function greeting(spec: GreetingSpec = {}): Buffer {
  const caps = (spec.capabilities ?? MYSQL_SERVER_CAPS) >>> 0;
  const nonce = spec.nonce ?? NONCE;
  const head = Buffer.alloc(4);
  head.writeUInt32LE(spec.connectionId ?? 42);
  const middle = Buffer.alloc(2 + 1 + 2 + 2 + 1 + 10);
  middle.writeUInt16LE(caps & 0xffff, 0);
  middle[2] = spec.charset ?? 255;
  middle.writeUInt16LE(0x0002, 3);
  middle.writeUInt16LE(caps >>> 16, 5);
  middle[7] = nonce.length + 1;
  return Buffer.concat([
    Buffer.from([10]),
    Buffer.from(`${spec.version ?? "8.4.13"}\0`),
    head,
    nonce.subarray(0, 8),
    Buffer.from([0]),
    middle,
    nonce.subarray(8),
    Buffer.from([0]),
    Buffer.from(`${spec.plugin ?? "caching_sha2_password"}\0`),
  ]);
}

export function okPacket(): Buffer {
  return Buffer.from([0x00, 0x00, 0x00, 0x02, 0x00, 0x00, 0x00]);
}

export function errPacket(errno: number, sqlState: string, message: string): Buffer {
  const code = Buffer.alloc(2);
  code.writeUInt16LE(errno);
  return Buffer.concat([Buffer.from([0xff]), code, Buffer.from(`#${sqlState}${message}`)]);
}

export function authSwitch(plugin: string, data: Buffer): Buffer {
  return Buffer.concat([Buffer.from([0xfe]), Buffer.from(`${plugin}\0`), data, Buffer.from([0])]);
}

export function moreData(data: Buffer): Buffer {
  return Buffer.concat([Buffer.from([0x01]), data]);
}

// ─── Server-side verification of the client scrambles ───

function sha(algorithm: "sha1" | "sha256", ...parts: Buffer[]): Buffer {
  const hash = createHash(algorithm);
  for (const part of parts) hash.update(part);
  return hash.digest();
}

function xor(left: Buffer, right: Buffer): Buffer {
  return Buffer.from(left.map((byte, index) => byte ^ (right[index] ?? 0)));
}

/** What mysql_native_password checks: SHA1(SHA1(response XOR SHA1(nonce + stored))) == stored. */
export function nativeMatches(response: Buffer, password: string, nonce: Buffer): boolean {
  if (password === "") return response.length === 0;
  const stored = sha("sha1", sha("sha1", Buffer.from(password)));
  const candidate = xor(response, sha("sha1", nonce, stored));
  return sha("sha1", candidate).equals(stored);
}

/** What caching_sha2_password checks on the fast path. */
export function sha2Matches(response: Buffer, password: string, nonce: Buffer): boolean {
  if (password === "") return response.length === 0;
  const stored = sha("sha256", sha("sha256", Buffer.from(password)));
  const candidate = xor(response, sha("sha256", stored, nonce));
  return sha("sha256", candidate).equals(stored);
}
