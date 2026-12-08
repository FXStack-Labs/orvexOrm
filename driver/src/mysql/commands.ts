// driver/src/mysql/commands.ts
// One command each: COM_QUERY (text protocol, no params), COM_STMT_PREPARE,
// COM_STMT_EXECUTE (binary protocol) and COM_STMT_CLOSE. A command that ends cleanly
// (even with a server error) leaves the connection idle; any other failure aborts it.

import type { BindValue } from "../fivem/params";
import { DriverError } from "../protocol/envelope";
import { PacketReader, protocolError } from "../transport/packet-reader";
import { decodeBinaryRow } from "./binary-row";
import { encodeExecute } from "./binds";
import type { PacketChannel } from "./channel";
import { COMMAND, PACKET } from "./constants";
import { parseErrPacket } from "./err-packet";
import { queryError } from "./query-errors";
import { failure, type Outcome, type Response, type ResultLimits, readResponse, success } from "./result-set";
import { decodeTextRow } from "./text-row";
import type { DecodeSettings } from "./values";

export type CommandContext = {
  readonly channel: PacketChannel;
  readonly settings: DecodeSettings;
  readonly limits: ResultLimits;
};

export type PreparedStatement = { readonly id: number; readonly paramCount: number };

const UNEXPECTED = "unexpected error while running a query";

/** Runs one command; a thrown error leaves the stream in an unknown state, so the connection is aborted. */
async function inCommand<T>(channel: PacketChannel, run: () => Promise<Outcome<T>>): Promise<T> {
  channel.beginCommand();
  let outcome: Outcome<T>;
  try {
    outcome = await run();
  } catch (error) {
    const typed = error instanceof DriverError ? error : new DriverError("INTERNAL_ERROR", UNEXPECTED, {}, error);
    channel.abort(typed);
    throw typed;
  }
  channel.endCommand();
  if (!outcome.ok) throw outcome.error;
  return outcome.value;
}

function withCommand(command: number, body: Buffer): Buffer {
  return Buffer.concat([Buffer.from([command]), body]);
}

export function runText(context: CommandContext, sql: string): Promise<Response> {
  const { channel, settings, limits } = context;
  return inCommand(channel, async () => {
    await channel.write(withCommand(COMMAND.QUERY, Buffer.from(sql, "utf8")));
    return readResponse(channel, (payload, columns) => decodeTextRow(payload, columns, settings), limits);
  });
}

async function readPrepareAnswer(channel: PacketChannel): Promise<Outcome<PreparedStatement>> {
  const first = await channel.read();
  if (first[0] === PACKET.ERR) return failure(queryError(parseErrPacket(first)));
  if (first[0] !== PACKET.OK) throw protocolError("unexpected answer to a prepare");
  const reader = new PacketReader(first);
  reader.u8();
  const id = reader.u32();
  const columnCount = reader.u16();
  const paramCount = reader.u16();
  // Parameter then column definitions (no EOF packets with DEPRECATE_EOF): EXECUTE sends
  // the column metadata again, and that one is used to decode.
  for (let index = 0; index < paramCount + columnCount; index += 1) await channel.read();
  return success({ id, paramCount });
}

export function prepare(context: CommandContext, sql: string): Promise<PreparedStatement> {
  const { channel } = context;
  return inCommand(channel, async () => {
    await channel.write(withCommand(COMMAND.STMT_PREPARE, Buffer.from(sql, "utf8")));
    return readPrepareAnswer(channel);
  });
}

export function execute(
  context: CommandContext,
  statement: PreparedStatement,
  params: readonly BindValue[],
): Promise<Response> {
  const { channel, settings, limits } = context;
  const payload = encodeExecute(statement.id, params);
  return inCommand(channel, async () => {
    await channel.write(payload);
    return readResponse(channel, (row, columns) => decodeBinaryRow(row, columns, settings), limits);
  });
}

/** COM_STMT_CLOSE has no answer. */
export function closeStatement(context: CommandContext, statementId: number): Promise<void> {
  const body = Buffer.alloc(4);
  body.writeUInt32LE(statementId);
  return inCommand(context.channel, async () => {
    await context.channel.write(withCommand(COMMAND.STMT_CLOSE, body));
    return success(undefined);
  });
}
