// driver/src/postgres/constants.ts
// Type OIDs the decoder knows (pg_type); any other type is read as text.

import { protocolError } from "../transport/packet-reader";

export const OID = {
  BOOL: 16,
  BYTEA: 17,
  INT8: 20,
  INT2: 21,
  INT4: 23,
  TEXT: 25,
  OID: 26,
  JSON: 114,
  FLOAT4: 700,
  FLOAT8: 701,
  VARCHAR: 1043,
  DATE: 1082,
  TIME: 1083,
  TIMESTAMP: 1114,
  TIMESTAMPTZ: 1184,
  INTERVAL: 1186,
  NUMERIC: 1700,
  UUID: 2950,
  JSONB: 3802,
} as const;

/** Bind formats: text for every value, binary for bytea (plan §3.3). */
export const FORMAT = { TEXT: 0, BINARY: 1 } as const;

/** Transaction status of ReadyForQuery. */
export type TxStatus = "I" | "T" | "E";

const TX_STATUSES: ReadonlySet<string> = new Set(["I", "T", "E"]);

/** The status byte of a ReadyForQuery payload; anything else is a protocol error. */
export function readTxStatus(payload: Buffer): TxStatus {
  const status = payload.length === 1 ? String.fromCharCode(payload[0] as number) : "";
  if (!TX_STATUSES.has(status)) throw protocolError("invalid transaction status");
  return status as TxStatus;
}
