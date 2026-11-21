// driver/src/mysql/binds.ts
// COM_STMT_EXECUTE payload with typed binds (plan §3.2): safe integer → LONGLONG, bigint →
// LONGLONG (unsigned flag at 2^63 and above), other finite number → DOUBLE, boolean → TINY,
// string → VAR_STRING, Buffer → BLOB, null → NULL. Values never touch the SQL text.

import type { BindValue } from "../fivem/params";
import { DriverError } from "../protocol/envelope";
import { PacketWriter } from "../transport/packet-writer";
import { COMMAND, COLUMN_TYPE as T } from "./constants";

const NO_CURSOR = 0x00;
const ITERATIONS = 1;
const NEW_PARAMS_BOUND = 1;
const UNSIGNED_FLAG = 0x80;
const INT64_MIN = -(2n ** 63n);
const INT64_MAX = 2n ** 63n - 1n;
const UINT64_MAX = 2n ** 64n - 1n;

type Bind = { readonly type: number; readonly flag: number; readonly value: Buffer | null };

function invalid(position: number, reason: string): DriverError {
  return new DriverError("PARAMS_INVALID", `params[${position}] ${reason}`, { index: position });
}

function int64(value: bigint): Buffer {
  const bytes = Buffer.alloc(8);
  bytes.writeBigInt64LE(value);
  return bytes;
}

function bigintBind(value: bigint, position: number): Bind {
  if (value >= INT64_MIN && value <= INT64_MAX) return { type: T.LONGLONG, flag: 0, value: int64(value) };
  if (value > INT64_MAX && value <= UINT64_MAX) {
    const bytes = Buffer.alloc(8);
    bytes.writeBigUInt64LE(value);
    return { type: T.LONGLONG, flag: UNSIGNED_FLAG, value: bytes };
  }
  throw invalid(position, "is an integer outside the 64-bit range");
}

function numberBind(value: number, position: number): Bind {
  if (!Number.isFinite(value)) throw invalid(position, "is NaN or infinite, which SQL cannot store");
  if (Number.isSafeInteger(value)) return { type: T.LONGLONG, flag: 0, value: int64(BigInt(value)) };
  const bytes = Buffer.alloc(8);
  bytes.writeDoubleLE(value);
  return { type: T.DOUBLE, flag: 0, value: bytes };
}

function lenenc(bytes: Buffer): Buffer {
  return new PacketWriter().lenencBytes(bytes).toBuffer();
}

function toBind(value: BindValue, position: number): Bind {
  if (value === null) return { type: T.NULL, flag: 0, value: null };
  if (Buffer.isBuffer(value)) return { type: T.BLOB, flag: 0, value: lenenc(value) };
  switch (typeof value) {
    case "boolean":
      return { type: T.TINY, flag: 0, value: Buffer.from([value ? 1 : 0]) };
    case "bigint":
      return bigintBind(value, position);
    case "number":
      return numberBind(value, position);
    default:
      return { type: T.VAR_STRING, flag: 0, value: lenenc(Buffer.from(value, "utf8")) };
  }
}

export function encodeExecute(statementId: number, params: readonly BindValue[]): Buffer {
  const writer = new PacketWriter().u8(COMMAND.STMT_EXECUTE).u32(statementId).u8(NO_CURSOR).u32(ITERATIONS);
  if (params.length === 0) return writer.toBuffer();
  const binds = params.map((value, index) => toBind(value, index + 1));
  const bitmap = Buffer.alloc(Math.floor((binds.length + 7) / 8));
  binds.forEach((bind, index) => {
    if (bind.value === null) bitmap[index >> 3] = (bitmap[index >> 3] ?? 0) | (1 << (index & 7));
  });
  writer.bytes(bitmap).u8(NEW_PARAMS_BOUND);
  for (const bind of binds) writer.u8(bind.type).u8(bind.flag);
  for (const bind of binds) if (bind.value !== null) writer.bytes(bind.value);
  return writer.toBuffer();
}
